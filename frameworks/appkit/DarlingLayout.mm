#include <dlfcn.h>
#import "DarlingLayout.h"
#import <AppKit/NSPopUpButton.h>
#import <AppKit/NSClipView.h>
#import <AppKit/NSLayoutConstraint.h>
#import <AppKit/NSLayoutGuide.h>
#import <AppKit/NSWindow.h>
#import "NSViewLayoutInternal.h"
#import <Foundation/NSException.h>
#import <objc/runtime.h>
#include "third_party/kiwi/kiwi.h"
#include "DarlingLayoutCatch.h"
#include <map>
#include <memory>
#include <set>
#include <vector>
#include <cmath>
#include <algorithm>
#include <pthread.h>
#include <cstdio>
#include <cstdlib>

// Layout guides take part as rectangles without a view. The solved frame
// is set on the guide, measured from its owning view's own origin.
@interface NSLayoutGuide (DarlingLayout)
- (void) setFrame: (NSRect) frame;
@end

// LogicBridge: a pass used to solve the constraints of the whole window again when anything in it changed: a table row that
// came into sight, a value in a mixer strip. The subtree of a view whose own size no constraint can change is a problem of its
// own ("island"): the views in it are placed from its size, and nothing outside depends on them. Such views are those whose
// autoresizing mask is translated (their frame is given by required constraints) and
//   - whose size is not flexible: the translated constraints state its width and height as numbers; or
//   - that are tables: a table gives its rows their frames itself.
// A constraint between a view in the subtree and one outside of it makes the subtree part of the outer problem again. Every
// island has the engine of its root view, as if -layoutSubtreeIfNeeded had been sent to it, after the outer problem was solved
// (its size is known then). The records below say which problem a change belongs to, so that only that one is looked at again.
// LB_NO_LAYOUT_ISLANDS=1: one problem for the window, as before.
namespace {
struct Record {
    NSView *view = nil;           // a view that has engines (never retained; the entry goes with the view's engines)
    uint64_t changed = 0;         // generation of the latest change of the problem of this view
    uint64_t invalidated = 0;     // the same for intrinsic sizes and for frames of views that the solver sizes
    uint64_t below = 0;           // the latest change in an island below
    bool island = false;          // the last outer pass took the view for an island
    bool refused = false;         // a constraint held in the subtree names a view outside: never an island
};
class Records {
    std::vector<Record> slots;
    size_t used = 0; // entries and tombstones
    static NSView *gone() { return (NSView *)(uintptr_t)1; }
    static size_t hash(const void *p) { uintptr_t v = (uintptr_t)p >> 4; return (size_t)(v ^ (v >> 15) * 31); }
    size_t place(NSView *view) const {
        size_t mask = slots.size() - 1, i = hash(view) & mask, free = SIZE_MAX;
        for (;; i = (i + 1) & mask) {
            if (slots[i].view == view) return i;
            if (slots[i].view == gone()) { if (free == SIZE_MAX) free = i; }
            else if (slots[i].view == nil) return free == SIZE_MAX ? i : free;
        }
    }
public:
    Record *find(NSView *view) {
        if (slots.empty()) return nullptr;
        Record &r = slots[place(view)];
        return r.view == view ? &r : nullptr;
    }
    void add(NSView *view) {
        if (slots.empty() || used * 2 >= slots.size()) {
            size_t live = 0, room = 1024; // (tombstones need no room)
            for (const Record &r : slots) live += r.view != nil && r.view != gone();
            while (room < live * 4) room *= 2;
            std::vector<Record> old(room);
            old.swap(slots);
            used = 0;
            for (const Record &r : old)
                if (r.view != nil && r.view != gone()) { slots[place(r.view)] = r; ++used; }
        }
        size_t i = place(view);
        if (slots[i].view == view) return;
        if (slots[i].view == nil) ++used;
        slots[i] = Record();
        slots[i].view = view;
    }
    void remove(NSView *view) {
        if (Record *r = find(view)) { *r = Record(); r->view = gone(); }
    }
};
}
static pthread_mutex_t recordLock = PTHREAD_MUTEX_INITIALIZER;
static Records *allRecords; // (used with the lock held; never freed)
static Records &records() { if (allRecords == nullptr) allRecords = new Records(); return *allRecords; }
static bool islandsOn() { static int on = -1; if (on < 0) on = getenv("LB_NO_LAYOUT_ISLANDS") == NULL; return on; }
static void setIsland(NSView *view, bool island) {
    pthread_mutex_lock(&recordLock);
    if (Record *r = records().find(view)) r->island = island;
    pthread_mutex_unlock(&recordLock);
}
static Class tableClass() { static Class table; if (table == Nil) table = objc_getClass("NSTableView"); return table; }
static void registerView(NSView *view); // gives the view engines, and with them a record
static uint64_t islandPasses, islandSkips, outerPasses, outerSkips; // for LB_TRACE_LAYOUT

static uint64_t layoutGeneration = 1;
// The generation of the latest change that is in every view tree (DarlingLayoutInputsChanged).
static uint64_t everywhereGeneration = 1;
// The generation of the latest change that was not only an invalidated intrinsic size: a pass that began
// before it has to be made again.
static uint64_t structuralGeneration = 1;
// The same for the window fits, of the changes that are in every window's view tree (DarlingLayoutInputsChanged). The
// changes in one window are kept with its content view (windowFitStructural). A change of the frame of a view the
// solver sizes is in neither.
static uint64_t fitStructuralGeneration = 1;
static NSView *viewBeingPlaced;

static void advance(uint64_t *marker, uint64_t generation) {
    uint64_t seen = __atomic_load_n(marker, __ATOMIC_RELAXED);
    while (seen < generation &&
           !__atomic_compare_exchange_n(marker, &seen, generation, false, __ATOMIC_RELAXED, __ATOMIC_RELAXED))
        ;
}

void DarlingLayoutInputsChanged(void) {
    uint64_t generation = __atomic_add_fetch(&layoutGeneration, 1, __ATOMIC_RELAXED);
    advance(&structuralGeneration, generation);
    advance(&fitStructuralGeneration, generation);
    advance(&everywhereGeneration, generation);
}

// Something of the view changed that a pass reads: its frame, its constraints, its subviews (structural), or only its intrinsic
// size, or the frame of a view the solver sizes. The generation was advanced for it. The change belongs to the problem the view
// is an item of and, if the view is the root of an island, to that one too.
extern "C" __attribute__((visibility("hidden"))) void DarlingLayoutViewChanged(NSView *view, BOOL structural) {
    uint64_t generation = DarlingLayoutGeneration();
    static int trace = -1;
    if (trace < 0) trace = getenv("LB_TRACE_PASSES") != NULL;
    if (trace) {
        Dl_info a = {0}, b = {0}, c = {0};
        dladdr(__builtin_return_address(0), &a); dladdr(__builtin_return_address(1), &b); dladdr(__builtin_return_address(2), &c);
        fprintf(stderr, "LB_CHANGED %llu %s %p structural %d by %s < %s < %s\n", (unsigned long long)generation, object_getClassName(view), view, structural, a.dli_sname ?: "?", b.dli_sname ?: "?", c.dli_sname ?: "?");
    }
    pthread_mutex_lock(&recordLock);
    Records &all = records();
    bool own = true;
    for (NSView *v = view; v != nil; v = [v superview]) {
        Record *r = all.find(v);
        if (r == nullptr) continue;
        if (!own) r->below = generation;
        else if (structural) r->changed = generation;
        else r->invalidated = generation;
        if (v != view && r->island) own = false;
    }
    pthread_mutex_unlock(&recordLock);
}

uint64_t DarlingLayoutFrameChanged(void) {
    return __atomic_add_fetch(&layoutGeneration, 1, __ATOMIC_RELAXED);
}

uint64_t DarlingLayoutIntrinsicSizeInvalidated(void) {
    return __atomic_add_fetch(&layoutGeneration, 1, __ATOMIC_RELAXED);
}

uint64_t DarlingLayoutGeneration(void) {
    return __atomic_load_n(&layoutGeneration, __ATOMIC_RELAXED);
}

BOOL DarlingLayoutIsPlacing(NSView *view) {
    return viewBeingPlaced != nil && view != nil && (view == viewBeingPlaced || [view isDescendantOf:viewBeingPlaced]);
}

namespace {
// What a pass read from a view besides its frame and constraints, each only if the pass used it. A view whose
// intrinsic size was invalidated has the solver give the same result when it still answers the same.
struct ViewReads {
    bool intrinsic = false, insets = false, firstBaseline = false, lastBaseline = false;
    NSSize intrinsicSize = NSZeroSize;
    NSEdgeInsets alignmentInsets = NSEdgeInsetsMake(0, 0, 0, 0);
    CGFloat firstBaselineOffset = 0, lastBaselineOffset = 0;
    // The hugging and compression resistance priorities, by orientation, that came with the intrinsic size.
    NSLayoutPriority hugging[2] = {0, 0}, compression[2] = {0, 0};
    // The frame the layout pass left a view it sizes, and whether its origin was not solved but kept from the frame the view
    // had (no constraint mentions it): a later move of a kept origin is no input of the next pass.
    bool placed = false;
    NSRect applied = NSZeroRect;
    bool keptX = false, keptY = false;
};

struct Geometry {
    kiwi::Variable x, y, width, height;
    ViewReads reads;
};

// Identifies a constraint from one pass to the next: the NSLayoutConstraint it stands
// for, or the item a generated constraint (frame, autoresizing, size floor) belongs to and its
// place among that item's generated constraints.
struct Key {
    void *owner;
    int ordinal;
    bool operator<(const Key &other) const {
        return owner != other.owner ? owner < other.owner : ordinal < other.ordinal;
    }
};

// kiwi reduces expressions to one term per variable, ordered by variable, so equal constraints
// have equal term lists.
bool sameConstraint(const kiwi::Constraint &a, const kiwi::Constraint &b) {
    if (a.op() != b.op() || a.strength() != b.strength())
        return false;
    const kiwi::Expression &first = a.expression(), &second = b.expression();
    if (first.constant() != second.constant() || first.terms().size() != second.terms().size())
        return false;
    for (size_t i = 0; i < first.terms().size(); ++i) {
        const kiwi::Term &one = first.terms()[i], &other = second.terms()[i];
        if (!one.variable().equals(other.variable()) || one.coefficient() != other.coefficient())
            return false;
    }
    return true;
}

// Whether an optional constraint is met by the solver's current values.
bool satisfied(const kiwi::Constraint &constraint) {
    double residual = constraint.expression().value();
    return kiwi::impl::nearZero(residual) ||
        (constraint.op() == kiwi::OP_LE && residual < 0) ||
        (constraint.op() == kiwi::OP_GE && residual > 0);
}

// A constraint solver for one view's subtree that is kept from one pass to the next. Each pass
// derives all constraints from the views again and compares them with the ones the solver was
// made with.
//
// Optional constraints are met by priority: a lower priority never at the expense of a higher
// one, so each priority is solved after the one above it, with that one fixed at what it reached.
// The solver keeps those fixes, one set per priority. A pass whose required constraints and root
// size are those of the last rebuild keeps the priorities from the top down to the first one whose
// constraints changed, and solves only the ones below; a pass that changed none of them does not
// touch the solver. When the required constraints or the root size changed (a window being
// resized, a view added), the solver is made again, because every priority was solved on top of them.
//
// Where a priority has no unique optimum (an ambiguous layout, or constraints of one priority that
// contradict each other), the kept fixes can pick another result than a rebuild would, at that
// priority and so at the ones below it, so such a layout may depend on the order of the changes that
// led to it. Where every priority has a unique optimum the result is the same as a rebuild's.
//
// The vertical axis runs downwards from the root's top edge whatever the root's flippedness,
// so that a change of the root's height leaves the constraints of its subtree as they are.
class Engine {
public:
    enum Mode { LayoutMode, FitMode };

    explicit Engine(Mode mode) : mode(mode) {}

    bool busy = false;

    // The roots of the islands the last pass left out, in the order of the view tree, and the size the root had then.
    std::vector<NSView *> islands;
    NSSize laidOutSize = NSMakeSize(-1, -1);
    // A constraint held in the subtree names an item outside of it (the root is no island then).
    bool escapes = false;

    // Solves with the root held at its bounds and sets the frames of the views laid out with
    // constraints, and of layout guides. An island without constraints still has the views that are to be laid out with
    // constraints but have none: they were part of the window's pass.
    void layout(NSView *view, bool island = false) {
        Pass pass(*this, view);
        laidOutSize = [view bounds].size;
        if (island && escapes) { pass.done = true; return; }
        if ([constraints count] == 0) {
            bool any = false;
            if (island || !islands.empty())
                for (NSView *v : traversal) if (v != root && ![v translatesAutoresizingMaskIntoConstraints]) { any = true; break; }
            if (!any) { pass.done = true; return; }
        }
        solve();
        applyResults();
        pass.done = true;
    }

    // The root's size when it is pulled towards target at the given priority instead of being
    // held at its bounds. No view is changed. Returns false when the subtree has no constraints
    // and onlyWithConstraints is set.
    bool fit(NSView *view, NSSize target, double priority, bool onlyWithConstraints, NSSize *result) {
        Pass pass(*this, view);
        if (onlyWithConstraints && [constraints count] == 0) { pass.done = true; return false; }
        this->target = target;
        targetPriority = priority;
        solve();
        Geometry &g = geometry.at(root);
        *result = NSMakeSize(g.width.value(), g.height.value());
        pass.done = true;
        return true;
    }

    const DarlingLayoutSolveCounts &solveCounts() const { return counts; }

    // -fittingSize runs on the same engine as the window fit, without recording the generation it read at.
    void forgetReads() { intrinsicSizesKnown = false; }

    // Whether the views of the subtree whose intrinsic size was invalidated after generation `since` still answer
    // what the last pass read from them (a view that pass read nothing from is no input of it).
    bool intrinsicSizesUnchanged(NSView *view, uint64_t since) {
        return intrinsicSizesKnown && !busy && unchangedSince(view, since);
    }

    enum Answer { Unseen, Same, Changed };
    // What the view's intrinsic size and the other things the last pass read from it are now, against what the pass
    // read. Unseen when the pass read no intrinsic size from it (the root of a pass, a view whose size nothing asks
    // for). Changed when it answers another thing, and also while a pass is running or when the last one did not run
    // to its end: nothing is known then.
    Answer answerOf(NSView *view) {
        auto found = geometry.find(view);
        if (found == geometry.end())
            return Unseen;
        if (!intrinsicSizesKnown || busy)
            return Changed;
        if (!found->second.reads.intrinsic)
            return Unseen;
        return readsUnchanged(view, found->second.reads) ? Same : Changed;
    }

private:
    Mode mode;
    // The views and layout guides of the subtree, each a rectangle in the solver's coordinates.
    std::map<id, Geometry> geometry;
    // The optional constraints of one priority, and what the solver holds for them once they are solved:
    // satisfied ones as required constraints, unsatisfied ones as equalities at the residual they were left with.
    struct Soft { Key key; kiwi::Constraint constraint; };
    struct Tier { double priority; std::vector<Soft> items; std::vector<kiwi::Constraint> frozen; };
    DarlingLayoutSolveCounts counts = {0, 0, 0, 0};
    // Whether the reads in the geometry are those of the last pass, which ran to its end.
    bool intrinsicSizesKnown = false;
    // Per pass.
    NSView *root = nil;
    std::vector<NSView *> traversal;
    std::vector<NSLayoutGuide *> guides;
    std::set<id> seen;
    NSMutableArray *constraints = nil;
    struct Item { Key key; kiwi::Constraint constraint; NSLayoutConstraint *source; };
    std::vector<Item> required;
    // LogicBridge (R559): constraints that share variables, those of the root (which are held at given values) left out.
    struct Part {
        kiwi::Solver solver;
        // The solved priorities, highest first; the solver holds them on top of the last rebuild's required constraints.
        std::vector<Tier> tiers;
        bool solved = false;
        // The required constraints the last full rebuild had to break, and all the required constraints
        // it was given. While a pass is given the same ones the broken ones stay out of the solver and
        // the solver is kept, as a required constraint that conflicts is broken once, not again each
        // time the layout runs.
        std::map<Key, kiwi::Constraint> broken, scratchRequired;
        // What the root was held at then, of the values it uses (x, y, width, height): a constraint that conflicted with them may not now.
        double scratchHeld[4] = {0, 0, 0, 0};
        // Per pass.
        bool inUse = false;
        unsigned uses = 0;
        std::vector<const Item *> required;
        std::map<double, std::vector<Soft>, std::greater<double>> optional;
    };
    // By the first of its variables (by address; the constraints of the part keep it).
    std::map<kiwi::Variable, std::unique_ptr<Part>> parts;
    std::unique_ptr<Part> rootPart; // constraints on nothing but the root
    std::map<double, std::vector<Soft>, std::greater<double>> optional;
    id generatedOwner = nil;
    int generatedOrdinal = 0;
    NSSize target = NSZeroSize;
    double targetPriority = 0;

    // Sets up and tears down one pass. A pass that ends with an exception leaves the solver in an
    // unknown state, so it is made again from scratch the next time.
    struct Pass {
        Engine &engine;
        bool done = false;
        Pass(Engine &engine, NSView *view) : engine(engine) {
            engine.busy = true;
            engine.begin(view);
        }
        ~Pass() {
            engine.intrinsicSizesKnown = done;
            if (!done)
                engine.reset();
            engine.end();
            engine.busy = false;
        }
    };

    void begin(NSView *view) {
        intrinsicSizesKnown = false;
        for (auto &entry : geometry) entry.second.reads = ViewReads();
        root = view;
        constraints = [[NSMutableArray alloc] init];
        islands.clear();
        escapes = false;
        collect(root);
        settleIslands();
    }

    void end() {
        // Items that left the subtree take nothing in the solver any more: the constraints that mention
        // them were derived from the subtree, so the next pass rebuilds the solver.
        for (auto entry = geometry.begin(); entry != geometry.end();) {
            if (seen.count(entry->first)) ++entry;
            else entry = geometry.erase(entry);
        }
        [constraints release];
        constraints = nil;
        root = nil;
        traversal.clear(); guides.clear(); seen.clear();
        required.clear(); optional.clear();
    }

    // Whether the view still answers what the last pass read from it (nothing, if the pass did not use it).
    static bool readsUnchanged(NSView *view, const ViewReads &read) {
        if (read.intrinsic) {
            NSSize now = [view _intrinsicContentSizeForLayout];
            if (now.width != read.intrinsicSize.width || now.height != read.intrinsicSize.height)
                return false;
            // A button's default hugging priority follows its bezel and image, which are invalidated, not set.
            for (int axis = 0; axis < 2; ++axis)
                if ([view contentHuggingPriorityForOrientation:(NSLayoutConstraintOrientation)axis] != read.hugging[axis] ||
                    [view contentCompressionResistancePriorityForOrientation:(NSLayoutConstraintOrientation)axis] !=
                            read.compression[axis])
                    return false;
        }
        if (read.insets) {
            NSEdgeInsets now = [view alignmentRectInsets];
            if (now.top != read.alignmentInsets.top || now.left != read.alignmentInsets.left ||
                now.bottom != read.alignmentInsets.bottom || now.right != read.alignmentInsets.right)
                return false;
        }
        if (read.firstBaseline && [view firstBaselineOffsetFromTop] != read.firstBaselineOffset)
            return false;
        if (read.lastBaseline && [view lastBaselineOffsetFromBottom] != read.lastBaselineOffset)
            return false;
        return true;
    }

    bool unchangedSince(NSView *view, uint64_t since) {
        if ([view _intrinsicInvalidatedAt] > since) {
            auto found = geometry.find(view);
            if (found == geometry.end())
                return false;
            const ViewReads &read = found->second.reads;
            // A frame an application sets on a view the pass sized stays until a pass is made for another reason, as far as it
            // only moves an origin that no constraint mentions: nothing depends on that origin. A new size, or an origin the
            // constraints decide, is solved or laid out by the next pass (the view's own -layout and the placing of its subviews
            // follow its size, and in an unflipped superview the height also sets where its top edge is).
            // A view the solver sizes that the pass did not place (it ran without constraints) is laid out again.
            bool solverSized = mode == LayoutMode && ![view translatesAutoresizingMaskIntoConstraints] && geometry.count([view superview]);
            if (solverSized && !read.placed)
                return false;
            if (solverSized) {
                NSRect now = [view frame];
                if ((!read.keptX && now.origin.x != read.applied.origin.x) || (!read.keptY && now.origin.y != read.applied.origin.y) ||
                    now.size.width != read.applied.size.width || now.size.height != read.applied.size.height)
                    return false;
            }
            if (!readsUnchanged(view, read))
                return false;
        }
        // What is in an island is no input of this pass.
        if (view != root && isIsland(view))
            return true;
        NSArray *children = [view subviews];
        for (NSUInteger i = 0; i < [children count]; i++)
            if (!unchangedSince([children objectAtIndex:i], since))
                return false;
        return true;
    }

    bool isIsland(NSView *view) const { return std::binary_search(sortedIslands.begin(), sortedIslands.end(), view); }
    std::vector<NSView *> sortedIslands;

    static bool canBeIsland(NSView *view) {
        if (!islandsOn() || ![view translatesAutoresizingMaskIntoConstraints] || [[view subviews] count] == 0)
            return false;
        if (([view autoresizingMask] & (NSViewWidthSizable | NSViewHeightSizable)) != 0 && ![view isKindOfClass:tableClass()])
            return false;
        pthread_mutex_lock(&recordLock);
        Record *r = records().find(view);
        bool refused = r != nullptr && r->refused;
        pthread_mutex_unlock(&recordLock);
        return !refused;
    }

    static NSView *viewOf(id item) {
        return [item isKindOfClass:[NSLayoutGuide class]] ? [(NSLayoutGuide *)item owningView] : (NSView *)item;
    }

    // Takes the subtrees that a collected constraint reaches into back into this problem, and notes the islands that are left.
    void settleIslands() {
        std::vector<NSView *> inside(traversal);
        std::sort(inside.begin(), inside.end());
        std::set<NSView *> candidates(islands.begin(), islands.end());
        for (NSUInteger i = 0; i < [constraints count]; i++) {
            NSLayoutConstraint *constraint = [constraints objectAtIndex:i];
            if (![constraint isActive]) continue;
            id items[2] = {[constraint firstItem], [constraint secondItem]};
            for (id item : items) {
                if (item == nil) continue;
                NSView *view = viewOf(item);
                // The edges of an island's root are known outside; its guides are inside.
                if (view == nil || (std::binary_search(inside.begin(), inside.end(), view) && (view == item || !candidates.count(view))))
                    continue;
                NSView *v = view;
                while (v != nil && v != root) {
                    if (candidates.count(v) && !(v == view && view == item)) {
                        candidates.erase(v);
                        if (mode == LayoutMode) setIsland(v, false);
                        islands.erase(std::find(islands.begin(), islands.end(), v));
                        size_t before = traversal.size(), known = islands.size();
                        collectContents(v);
                        inside.insert(inside.end(), traversal.begin() + before, traversal.end());
                        std::sort(inside.begin(), inside.end());
                        candidates.insert(islands.begin() + known, islands.end());
                        v = view; // (it may be inside an island of the subtree just opened)
                        continue;
                    }
                    v = [v superview];
                }
                if (v == nil) escapes = true;
            }
        }
        sortedIslands = islands;
        std::sort(sortedIslands.begin(), sortedIslands.end());
        if (mode == LayoutMode)
            for (NSView *view : islands) {
                registerView(view);
                setIsland(view, true);
            }
    }

    void reset() {
        parts.clear();
        rootPart.reset();
    }

    void collect(NSView *view) {
        traversal.push_back(view);
        if (view != root && canBeIsland(view)) {
            islands.push_back(view);
            return;
        }
        if (view != root && mode == LayoutMode) setIsland(view, false);
        collectContents(view);
    }

    void collectContents(NSView *view) {
        [constraints addObjectsFromArray:[view constraints]];
        NSArray *viewGuides = [view layoutGuides];
        for (NSUInteger i = 0; i < [viewGuides count]; i++) {
            NSLayoutGuide *guide = [viewGuides objectAtIndex:i];
            guides.push_back(guide);
        }
        NSArray *children = [view subviews];
        for (NSUInteger i = 0; i < [children count]; i++) collect([children objectAtIndex:i]);
    }

    // Maps a rectangle in the root's coordinates to the solver's.
    NSRect solverRect(NSRect rect) const {
        if (![root isFlipped])
            rect.origin.y = NSMaxY([root bounds]) - NSMaxY(rect);
        return rect;
    }

    // The edges and sizes layout constraints refer to are those of the view's
    // alignment rectangle: the frame less the alignment insets.
    kiwi::Expression attribute(id item, NSInteger attr) {
        auto found = geometry.find(item);
        if (found == geometry.end() || !seen.count(item))
            [NSException raise:NSInvalidArgumentException format:@"Layout item is outside the view tree: %@", item];
        Geometry &g = found->second;
        bool isGuide = [item isKindOfClass:[NSLayoutGuide class]];
        NSView *view = isGuide ? [(NSLayoutGuide *)item owningView] : (NSView *)item;
        if (attr == NSLayoutAttributeLeading || attr == NSLayoutAttributeTrailing) {
            bool rtl = [view userInterfaceLayoutDirection] == NSUserInterfaceLayoutDirectionRightToLeft;
            if (attr == NSLayoutAttributeLeading)
                attr = rtl ? NSLayoutAttributeRight : NSLayoutAttributeLeft;
            else
                attr = rtl ? NSLayoutAttributeLeft : NSLayoutAttributeRight;
        }
        NSEdgeInsets insets = isGuide ? NSEdgeInsetsMake(0, 0, 0, 0) : [view alignmentRectInsets];
        if (!isGuide) {
            g.reads.insets = true;
            g.reads.alignmentInsets = insets;
        }
        // Insets name the visual sides; y runs downwards in the solver.
        kiwi::Expression left = g.x + insets.left;
        kiwi::Expression right = g.x + g.width - insets.right;
        kiwi::Expression above = g.y + insets.top;
        kiwi::Expression below = g.y + g.height - insets.bottom;
        switch (attr) {
        case NSLayoutAttributeLeft: return left;
        case NSLayoutAttributeRight: return right;
        case NSLayoutAttributeTop: return above;
        case NSLayoutAttributeBottom: return below;
        case NSLayoutAttributeWidth: return g.width - (insets.left + insets.right);
        case NSLayoutAttributeHeight: return g.height - (insets.top + insets.bottom);
        case NSLayoutAttributeCenterX: return (left + right) * 0.5;
        case NSLayoutAttributeCenterY: return (above + below) * 0.5;
        case NSLayoutAttributeFirstBaseline:
            if (isGuide) break;
            g.reads.firstBaseline = true;
            g.reads.firstBaselineOffset = [view firstBaselineOffsetFromTop];
            return above + g.reads.firstBaselineOffset;
        case NSLayoutAttributeLastBaseline:
            if (isGuide) break;
            g.reads.lastBaseline = true;
            g.reads.lastBaselineOffset = [view lastBaselineOffsetFromBottom];
            return below - g.reads.lastBaselineOffset;
        default:
            break;
        }
        [NSException raise:NSInvalidArgumentException format:@"Unsupported layout attribute: %ld", (long)attr];
        return kiwi::Expression();
    }

    // Records a constraint of the pass; an optional one has its priority as strength. `source`
    // is the constraint it stands for, nil for a generated one.
    void add(const kiwi::Constraint &constraint, NSLayoutConstraint *source = nil) {
        Key key = source ? Key{source, 0} : Key{generatedOwner, generatedOrdinal++};
        if (constraint.strength() == kiwi::strength::required) {
            required.push_back(Item{key, constraint, source});
        } else {
            optional[constraint.strength()].push_back(Soft{key, constraint});
        }
    }

    void intrinsic(NSView *view, Geometry &g) {
        NSSize size = [view _intrinsicContentSizeForLayout];
        NSEdgeInsets insets = [view alignmentRectInsets];
        g.reads.intrinsic = true;
        g.reads.intrinsicSize = size;
        for (int axis = 0; axis < 2; ++axis) {
            g.reads.hugging[axis] = [view contentHuggingPriorityForOrientation:(NSLayoutConstraintOrientation)axis];
            g.reads.compression[axis] = [view contentCompressionResistancePriorityForOrientation:(NSLayoutConstraintOrientation)axis];
        }
        g.reads.insets = true;
        g.reads.alignmentInsets = insets;
        // The intrinsic size is that of the alignment rectangle.
        kiwi::Expression dimensions[] = {g.width - (insets.left + insets.right),
                                         g.height - (insets.top + insets.bottom)};
        double values[] = {size.width, size.height};
        for (int axis = 0; axis < 2; ++axis) {
            if (values[axis] == NSViewNoIntrinsicMetric) continue;
            if (!std::isfinite(values[axis]) || values[axis] < 0)
                [NSException raise:NSInvalidArgumentException format:@"Invalid intrinsic size for %@", view];
            double hugging = [view contentHuggingPriorityForOrientation:(NSLayoutConstraintOrientation)axis];
            double compression = [view contentCompressionResistancePriorityForOrientation:(NSLayoutConstraintOrientation)axis];
            // Where a label and a list button resist equally and there is not room for both, the list button gives way: it shortens the
            // name of its item, a cut label cannot be read. (Audio settings: the names of Windows' devices are longer than a Mac's.)
            if (axis == 0 && compression > 1 && compression < NSLayoutPriorityRequired && [view isKindOfClass:[NSPopUpButton class]])
                compression -= 0.5;
            add((dimensions[axis] <= values[axis]) | hugging);
            add((dimensions[axis] >= values[axis]) | compression);
        }
    }

    // One axis of a view whose autoresizing mask is translated into constraints. The low margin,
    // the size and the high margin of the view's frame in its superview are each either fixed or
    // flexible; flexible ones share the superview's remaining extent in proportion to their size
    // when the layout started, as the autoresizing mask documentation describes.
    void autoresizingAxis(kiwi::Variable &position, kiwi::Variable &extent, kiwi::Variable &parentPosition,
                          kiwi::Variable &parentExtent, double low, double size, double high,
                          bool lowFlexible, bool sizeFlexible, bool highFlexible) {
        kiwi::Expression comps[3] = {position - parentPosition, kiwi::Expression(extent),
                                     parentPosition + parentExtent - position - extent};
        double original[3] = {low, size, high};
        bool flexible[3] = {lowFlexible, sizeFlexible, highFlexible};
        if (!lowFlexible && !sizeFlexible && !highFlexible) {
            // Nothing flexible: the view keeps its distance from the low edge and its size.
            add(comps[0] == low);
            add(comps[1] == size);
            return;
        }
        kiwi::Expression fixedSum;
        double total = 0;
        int flexibleCount = 0;
        for (int i = 0; i < 3; ++i) {
            if (flexible[i]) { total += original[i]; ++flexibleCount; }
            else { add(comps[i] == original[i]); fixedSum = fixedSum + comps[i]; }
        }
        kiwi::Expression remaining = parentExtent - fixedSum;
        for (int i = 0; i < 3; ++i) {
            if (!flexible[i]) continue;
            double share = total > 0 ? original[i] / total : 1.0 / flexibleCount;
            add(comps[i] == remaining * share);
        }
    }

    void autoresizing(NSView *view, Geometry &g) {
        NSView *parent = [view superview];
        Geometry &p = geometry.at(parent);
        NSRect frame = [view frame];
        NSRect bounds = [parent bounds];
        NSUInteger mask = [view autoresizingMask];
        double lowX = frame.origin.x - bounds.origin.x;
        autoresizingAxis(g.x, g.width, p.x, p.width, lowX, frame.size.width, bounds.size.width - lowX - frame.size.width,
                         mask & NSViewMinXMargin, mask & NSViewWidthSizable, mask & NSViewMaxXMargin);
        double nearY = frame.origin.y - bounds.origin.y;
        double farY = bounds.size.height - nearY - frame.size.height;
        // The solver's y axis runs downwards; an unflipped superview sees its margins swapped.
        if ([parent isFlipped])
            autoresizingAxis(g.y, g.height, p.y, p.height, nearY, frame.size.height, farY,
                             mask & NSViewMinYMargin, mask & NSViewHeightSizable, mask & NSViewMaxYMargin);
        else
            autoresizingAxis(g.y, g.height, p.y, p.height, farY, frame.size.height, nearY,
                             mask & NSViewMaxYMargin, mask & NSViewHeightSizable, mask & NSViewMinYMargin);
    }

    // The Auto Layout documentation says an ambiguous layout has several valid solutions and the system picks one.
    // A variable no constraint mentions is never solved, so its view landed at the root's origin on that axis
    // (0 in the root's coordinates). That axis keeps the view's
    // position in its superview, which is what macOS 26.7.3 and 10.14.4 give (black-box observation with the test
    // below, tier 2). Scope: only an axis no constraint
    // mentions; one that is mentioned but undetermined (a container pinned only to its own subviews) is not kept.
    // A width or height that no constraint decides (nothing but the view's own floor >= 0 decides it, see below for the
    // height) is kept the same way, at the size of the view's frame: no other view's result depends on it, and without it
    // the pass answers 0 for a size an application gave such a view from its own layout code.
    // Which height a constraint decides depends on the direction of the space the constraint lives in: the frame origin is
    // the edge a view's minY names, the BOTTOM edge in an unflipped space and the TOP edge in a flipped one, and an edge
    // that is not the origin edge (and the centre) is origin + height, so such a constraint decides the height too. A
    // constraint between the view and one of its own subviews or layout guides lives in the view's own space; any other
    // in the superview's. A height that only the origin edge, or nothing, mentions is kept; any other is solved, and with
    // nothing else deciding it ends at 0. The solver's y axis runs downwards, so in an unflipped space a constraint decides
    // the height when its coefficient on the height differs from the one on y (the bottom edge is y + height, the top edge
    // is y, the centre y + height / 2), and in a flipped one when it has a coefficient on the height. The autoresizing
    // constraints of a subview that translates its mask decide the height only through the height variable.
    // Evidence, macOS 26.1, tier 2. Probe P30 (xcode-mac-requests item 20, ui-dev/runs/p30-undetermined-size/p30-out.txt;
    // plain unflipped superviews, initial frame (30,20,200,100)):
    //   - nothing mentions the view (structure=none, lines 1-19): the whole frame is kept, also one the application sets
    //     once (mode=1, line 10: (40,25,300,150)) or from -viewWillDraw (mode=2, line 15), through idle cycles and a grow;
    //   - leading + top only (structure=pos mode=0, line 21): doc=(30,1104,200,0): width kept, height 0, y = 1124-20-0;
    //     with an application frame (mode=1, lines 28-29): set (40,25,300,150), then idle (30,1104,300,0), so origin
    //     and height are solved again and the width the application gave stays (mode=2, line 34: (30,1104,300,0));
    //     a subview with an intrinsic size 120 x 40 does not size it (structure=child, line 40: doc=(30,1104,200,0));
    //   - a width a constraint states wins over the application's (structure=width, line 67: 250, height 0); a width
    //     that only a sibling's constraint mentions goes to 0 (structure=sibling, line 78), as here (mentioned twice);
    //   - the counters settle: hostLayouts and docDraws stay flat over idle1/idle2 in every case.
    // Probe P30b (item 25, ui-dev/runs/p30b-flipped-position/p30b-out.txt), leading + one vertical constraint, the app sets
    // (40,25,300,150) after "shown", the width stays what the application gave in every row:
    //   - unflipped: top: height 0, y 1104 (lines 2, 4); bottom: the height is KEPT, y 20 (lines 8, 10: (30,20,300,150));
    //     centerY: height 0, y 562 (lines 14, 16); no vertical constraint: y and height kept (line 22: (30,25,300,150));
    //   - flipped: top: height KEPT, y 20 (lines 26, 28); bottom: height 0, y 1104 (lines 32, 34); centerY: height 0,
    //     y 562 (lines 38, 40); no vertical constraint: kept (line 46).
    //   - 20 display cycles with a -viewWillDraw that sets the same frame each time make no further Host layout pass
    //     (structure=none, lines 62-64: hostLayouts 3, 3, 3).
    // Probe of this change, macOS 26.7.3 (x86_64), tier 2: view and box flipped or not, one subview constrained to the view's
    // top, bottom, centre or (its top to the view's bottom) edge, or translating its mask: in a flipped box the height is
    // kept exactly when the subview's constraint names the edge that is not the origin edge of the VIEW's own space (an
    // unflipped view: bottom = bottom and top = bottom keep it, top = top and the centre decide it; a flipped view: the
    // reverse), and a subview that translates its mask never decides it; in an unflipped box the view's own top pin
    // decides it whatever the subview does (tests/appkit-layout-underconstrained-subview-edge.m).
    // Constraints of every priority count the same; no probe used a priority below required.
    // Not what macOS does, on purpose: macOS lays the superview out again after an application moves only the origin of a
    // view no constraint places (P30b "B", lines 50-53: hostLayouts 2, 3, 4, 5 for three origin moves); this engine does
    // not call for a pass then (see DarlingLayoutPassNeeded), because an application that moves such a view at every
    // display cycle kept the main thread busy. It does call for one after a size change (line 54: 6).
    // Test: tests/appkit-layout-underconstrained-origin.m, tests/appkit-layout-underconstrained-size.m,
    // tests/appkit-layout-underconstrained-subview-edge.m
    bool isAutoresizingConstraint(const Key &key) const {
        id owner = (id)key.owner;
        return owner != root && [owner isKindOfClass:[NSView class]] &&
               [(NSView *)owner translatesAutoresizingMaskIntoConstraints];
    }

    void keepUndeterminedOrigins() {
        std::vector<kiwi::Variable> mentioned;
        auto mention = [&](const Key &key, const kiwi::Constraint &constraint) {
            if (isAutoresizingConstraint(key)) return;
            for (const kiwi::Term &term : constraint.expression().terms())
                if (term.coefficient() != 0) mentioned.push_back(term.variable());
        };
        for (const Item &item : required) mention(item.key, item.constraint);
        for (const auto &tier : optional)
            for (const Soft &item : tier.second) mention(item.key, item.constraint);
        std::sort(mentioned.begin(), mentioned.end());
        auto mentions = [&](const kiwi::Variable &v) {
            auto range = std::equal_range(mentioned.begin(), mentioned.end(), v);
            return range.second - range.first;
        };
        // The constraints that decide the height of each view the solver sizes (see above), found by the coefficients on the
        // view's y and height variables of each constraint, and the view each item's variables are placed in.
        std::map<kiwi::Variable, std::pair<NSView *, bool>> tracked;
        std::map<kiwi::Variable, NSView *> placedIn;
        for (auto &entry : geometry) {
            // Items that left the subtree since the last pass are erased when this pass ends; they may be freed already.
            if (!seen.count(entry.first)) continue;
            id item = entry.first;
            bool isGuide = [item isKindOfClass:[NSLayoutGuide class]];
            NSView *view = isGuide ? [(NSLayoutGuide *)item owningView] : (NSView *)item;
            Geometry &g = entry.second;
            NSView *within = isGuide ? view : [view superview];
            placedIn[g.x] = within; placedIn[g.y] = within; placedIn[g.width] = within; placedIn[g.height] = within;
            if (!isGuide && view != root && ![view translatesAutoresizingMaskIntoConstraints]) {
                tracked[g.y] = {view, false};
                tracked[g.height] = {view, true};
            }
        }
        std::map<NSView *, long> decidedHeight;
        auto consider = [&](const Key &key, const kiwi::Constraint &constraint) {
            // A subview's generated autoresizing constraints are local to the parent and never decide its height.
            if (isAutoresizingConstraint(key)) return;
            std::map<NSView *, std::pair<double, double>> coefficients;
            std::set<NSView *> hosts;
            for (const kiwi::Term &term : constraint.expression().terms()) {
                auto placed = placedIn.find(term.variable());
                if (placed != placedIn.end()) hosts.insert(placed->second);
                auto found = tracked.find(term.variable());
                if (found == tracked.end()) continue;
                double &c = found->second.second ? coefficients[found->second.first].second : coefficients[found->second.first].first;
                c += term.coefficient();
            }
            for (const auto &entry : coefficients) {
                NSView *view = entry.first;
                double onY = std::fabs(entry.second.first), onHeight = std::fabs(entry.second.second);
                // A constraint between the view and one of its own subviews or layout guides names the view's edges in
                // the view's own space; any other names them in its superview's space. The edge that is not the origin
                // edge of that space (and the centre) is origin + height: the bottom edge in a flipped space, the top
                // edge in an unflipped one.
                bool flippedSpace = hosts.count(view) ? [view isFlipped] : [[view superview] isFlipped];
                bool decides = flippedSpace ? onHeight > 1e-9 : std::fabs(onY - onHeight) > 1e-9;
                if (decides) decidedHeight[view]++;
            }
        };
        for (const Item &item : required) consider(item.key, item.constraint);
        for (const auto &tier : optional)
            for (const Soft &item : tier.second) consider(item.key, item.constraint);
        for (NSView *view : traversal) {
            if (view == root || [view translatesAutoresizingMaskIntoConstraints]) continue;
            Geometry &g = geometry.at(view);
            bool keepX = mentions(g.x) == 0, keepY = mentions(g.y) == 0;
            // The floor of build() is the one mention of a size nothing else constrains.
            bool keepWidth = mentions(g.width) == 1;
            bool keepHeight = decidedHeight[view] == 1;
            if (!keepX && !keepY && !keepWidth && !keepHeight) continue;
            NSView *parent = [view superview];
            Geometry &p = geometry.at(parent);
            // The inverse of applyResults: the frame less the parent's bounds origin, which a clip view does not add.
            NSPoint offset = [parent isKindOfClass:[NSClipView class]] ? NSZeroPoint : [parent bounds].origin;
            NSPoint origin = NSMakePoint([view frame].origin.x - offset.x, [view frame].origin.y - offset.y);
            generatedOwner = view;
            generatedOrdinal = 500;
            if (keepX)
                add(g.x - p.x == origin.x);
            if (keepY) {
                if ([parent isFlipped])
                    add(g.y - p.y == origin.y);
                else
                    add(p.y + p.height - g.y - g.height == origin.y);
            }
            if (keepWidth)
                add(g.width == std::max<double>(0, [view frame].size.width));
            if (keepHeight)
                add(g.height == std::max<double>(0, [view frame].size.height));
            g.reads.keptX = keepX; g.reads.keptY = keepY;
        }
        generatedOwner = nil;
    }

    // A translated mask defines a child's frame from its parent, never the
    // reverse. No frame is applied from the solver to such a view. If the
    // whole branch has no other equations or output, its variables can be
    // eliminated before building the tableau. Keep all ancestors of inputs,
    // guides and nontranslating views, even across a scroll view boundary.
    void retainLayoutDependencies() {
        std::set<id> needed{root};
        for (NSLayoutConstraint *constraint in constraints) {
            if (![constraint isActive]) continue;
            needed.insert([constraint firstItem]);
            if (id other = [constraint secondItem]) needed.insert(other);
        }
        for (NSLayoutGuide *guide : guides) needed.insert([guide owningView]);
        for (auto it = traversal.rbegin(); it != traversal.rend(); ++it) {
            NSView *view = *it;
            if (view == root) continue;
            if (![view translatesAutoresizingMaskIntoConstraints] || needed.count(view)) {
                needed.insert([view superview]);
            } else {
                *it = nil;
            }
        }
        traversal.erase(std::remove(traversal.begin(), traversal.end(), (NSView *)nil), traversal.end());
        // Only retained views can be read by build() or applyResults().
        // Allocate their Kiwi variables in original traversal order. Entries
        // dropped this pass are absent from seen and released by end().
        for (NSView *view : traversal) {
            (void)geometry[view];
            seen.insert(view);
        }
        for (NSLayoutGuide *guide : guides) {
            (void)geometry[guide];
            seen.insert(guide);
        }
    }

    void build() {
        retainLayoutDependencies();
        for (NSView *view : traversal) {
            Geometry &g = geometry.at(view);
            generatedOwner = view;
            generatedOrdinal = 0;
            if (view == root) {
                if (mode == FitMode) {
                    add(g.x == 0.0); add(g.y == 0.0);
                    add(g.width >= 0.0); add(g.height >= 0.0);
                    intrinsic(view, g);
                } else {
                    NSRect bounds = [root bounds];
                    add(g.x == bounds.origin.x); add(g.y == ([root isFlipped] ? bounds.origin.y : 0.0));
                }
            } else if ([view translatesAutoresizingMaskIntoConstraints] && [view superview] &&
                       seen.count([view superview])) {
                autoresizing(view, g);
            } else if ([view translatesAutoresizingMaskIntoConstraints]) {
                NSRect frame = solverRect([view convertRect:[view bounds] toView:root]);
                add(g.x == frame.origin.x); add(g.y == frame.origin.y);
                add(g.width == frame.size.width); add(g.height == frame.size.height);
            } else {
                add(g.width >= 0.0); add(g.height >= 0.0);
                intrinsic(view, g);
            }
        }
        for (NSLayoutGuide *guide : guides) {
            Geometry &g = geometry.at(guide);
            generatedOwner = guide;
            generatedOrdinal = 0;
            add(g.width >= 0.0); add(g.height >= 0.0);
        }
        generatedOwner = nil;
        for (NSUInteger i = 0; i < [constraints count]; i++) {
            NSLayoutConstraint *constraint = [constraints objectAtIndex:i];
            if (![constraint isActive]) continue;
            double priority = [constraint priority];
            if (!std::isfinite(priority) || priority <= 0 || priority > NSLayoutPriorityRequired)
                [NSException raise:NSInvalidArgumentException format:@"Invalid layout priority: %@", constraint];
            double strength = priority == NSLayoutPriorityRequired ? kiwi::strength::required : priority;
            kiwi::Expression expression = attribute([constraint firstItem], [constraint firstAttribute]);
            if ([constraint secondItem])
                expression = expression - attribute([constraint secondItem], [constraint secondAttribute]) * [constraint multiplier];
            expression = expression - [constraint constant];
            switch ([constraint relation]) {
            case NSLayoutRelationEqual: add((expression == 0.0) | strength, constraint); break;
            case NSLayoutRelationLessThanOrEqual: add((expression <= 0.0) | strength, constraint); break;
            case NSLayoutRelationGreaterThanOrEqual: add((expression >= 0.0) | strength, constraint); break;
            default: [NSException raise:NSInvalidArgumentException format:@"Invalid constraint relation: %@", constraint];
            }
        }
        keepUndeterminedOrigins();
        if (mode == FitMode) {
            Geometry &g = geometry.at(root);
            generatedOwner = root;
            generatedOrdinal = 1000;
            add((g.width == (double)target.width) | targetPriority);
            add((g.height == (double)target.height) | targetPriority);
        }
    }

    void solve() {
        static int tracePasses = -1;
        if (tracePasses < 0) tracePasses = getenv("LB_TRACE_PASSES") != NULL;
        const double t0 = tracePasses ? CFAbsoluteTimeGetCurrent() : 0;
        build();
        const double t1 = tracePasses ? CFAbsoluteTimeGetCurrent() : 0;
        ++counts.passes;
        static int whole = -1, verify = -1;
        if (whole < 0) { whole = getenv("LB_LAYOUT_WHOLE") != NULL; verify = getenv("LB_VERIFY_LAYOUT") != NULL; }
        const bool one = whole || mode != LayoutMode; // (a root that is not held connects nearly everything)
        divide(one);
        bool rebuilt = false, changed = false;
        const double t2 = tracePasses ? CFAbsoluteTimeGetCurrent() : 0;
        if (tracePasses) {
            for (auto &entry : parts) {
                Part &part = *entry.second;
                const double from = CFAbsoluteTimeGetCurrent();
                bool again = false, some = false;
                solvePart(part, &again, &some);
                size_t soft = 0, loose = 0;
                for (const Tier &tier : part.tiers) { soft += tier.items.size(); for (const Soft &item : tier.items) if (!satisfied(item.constraint)) ++loose; }
                if (again || some) fprintf(stderr, "LB_PASS part of %s %s: uses %x required %zu soft %zu tiers %zu unsatisfied %zu broken %zu: %.0f us\n", object_getClassName(root), again ? "again" : "tiers", part.uses, part.required.size(), soft, part.tiers.size(), loose, part.broken.size(), (CFAbsoluteTimeGetCurrent() - from) * 1e6);
            }
            fprintf(stderr, "LB_PASS %s mode %d %.0fx%.0f views %zu parts %zu: build %.0f divide %.0f solve %.0f us\n", object_getClassName(root), (int)mode, [root bounds].size.width, [root bounds].size.height, traversal.size(), parts.size(), (t1 - t0) * 1e6, (t2 - t1) * 1e6, (CFAbsoluteTimeGetCurrent() - t2) * 1e6);
        }
        if (rootPart) solvePart(*rootPart, &rebuilt, &changed);
        for (auto &entry : parts) solvePart(*entry.second, &rebuilt, &changed);
        if (mode == LayoutMode) { // (no part may have used one of them: the frames are made from them all the same)
            double values[4];
            heldValues(values);
            Geometry &g = geometry.at(root);
            g.x.setValue(values[0]); g.y.setValue(values[1]); g.width.setValue(values[2]); g.height.setValue(values[3]);
        }
        if (rebuilt) ++counts.rebuilds;
        else if (!changed) ++counts.unchanged;
        if (verify && !one) compareWithWhole();
    }

    static const std::vector<kiwi::Term> &termsOf(const kiwi::Constraint &constraint) { return constraint.expression().terms(); }

    // Gives every constraint to its part.
    void divide(bool one) {
        for (auto &entry : parts) entry.second->inUse = false;
        if (rootPart) rootPart->inUse = false;
        std::vector<kiwi::Variable> held;
        const bool holds = mode == LayoutMode;
        if (holds) { Geometry &g = geometry.at(root); held = {g.x, g.y, g.width, g.height}; }
        auto heldAt = [&](const kiwi::Variable &v) { for (unsigned i = 0; i < held.size(); ++i) if (held[i].equals(v)) return (int)i; return -1; };
        std::vector<kiwi::Variable> all;
        auto note = [&](const kiwi::Constraint &constraint) { for (const kiwi::Term &term : termsOf(constraint)) if (heldAt(term.variable()) < 0) all.push_back(term.variable()); };
        for (const Item &item : required) note(item.constraint);
        for (const auto &tier : optional) for (const Soft &item : tier.second) note(item.constraint);
        std::sort(all.begin(), all.end());
        all.erase(std::unique(all.begin(), all.end(), [](const kiwi::Variable &a, const kiwi::Variable &b) { return a.equals(b); }), all.end());
        // The first variable of each set stands for it.
        std::vector<size_t> first(all.size());
        for (size_t i = 0; i < all.size(); ++i) first[i] = one ? 0 : i;
        auto placeOf = [&](const kiwi::Variable &v) { return (size_t)(std::lower_bound(all.begin(), all.end(), v) - all.begin()); };
        auto top = [&](size_t i) { while (first[i] != i) i = first[i] = first[first[i]]; return i; };
        auto join = [&](const kiwi::Constraint &constraint) {
            size_t known = SIZE_MAX;
            for (const kiwi::Term &term : termsOf(constraint)) {
                if (heldAt(term.variable()) >= 0) continue;
                size_t i = top(placeOf(term.variable()));
                if (known == SIZE_MAX) known = i;
                else if (i < known) { first[known] = i; known = i; }
                else first[i] = known;
            }
        };
        if (!one) {
            for (const Item &item : required) join(item.constraint);
            for (const auto &tier : optional) for (const Soft &item : tier.second) join(item.constraint);
        }
        auto partOf = [&](const kiwi::Constraint &constraint) -> Part & {
            Part *part = nullptr;
            unsigned uses = 0;
            for (const kiwi::Term &term : termsOf(constraint)) {
                int at = heldAt(term.variable());
                if (at >= 0) { uses |= 1u << at; continue; }
                if (part != nullptr) continue;
                std::unique_ptr<Part> &found = parts[all[top(placeOf(term.variable()))]];
                if (!found) found.reset(new Part());
                part = found.get();
            }
            if (part == nullptr) {
                if (one && !all.empty()) { std::unique_ptr<Part> &found = parts[all[0]]; if (!found) found.reset(new Part()); part = found.get(); }
                else { if (!rootPart) rootPart.reset(new Part()); part = rootPart.get(); }
            }
            if (!part->inUse) { part->inUse = true; part->uses = 0; part->required.clear(); part->optional.clear(); }
            part->uses |= one ? (holds ? 15u : 0u) : uses;
            return *part;
        };
        for (const Item &item : required) partOf(item.constraint).required.push_back(&item);
        for (const auto &tier : optional) for (const Soft &item : tier.second) partOf(item.constraint).optional[tier.first].push_back(item);
        for (auto entry = parts.begin(); entry != parts.end();) if (entry->second->inUse) ++entry; else entry = parts.erase(entry);
        if (rootPart && !rootPart->inUse) rootPart.reset();
    }

    void heldValues(double values[4]) const {
        NSRect bounds = [root bounds];
        values[0] = bounds.origin.x; values[1] = [root isFlipped] ? bounds.origin.y : 0.0; values[2] = bounds.size.width; values[3] = bounds.size.height;
    }

    void solvePart(Part &part, bool *rebuilt, bool *changed) {
        if (part.solved && sameRequired(part)) {
            if (solveChangedTiers(part)) *changed = true;
        } else {
            *rebuilt = true;
            solveFromScratch(part);
        }
    }

    // Whether this pass's required constraints are those of the last full rebuild.
    bool sameRequired(const Part &part) const {
        if (part.required.size() != part.scratchRequired.size()) return false;
        if (mode == LayoutMode) {
            double now[4];
            heldValues(now);
            for (int i = 0; i < 4; ++i) if ((part.uses >> i & 1) && now[i] != part.scratchHeld[i]) return false;
        }
        for (const Item *item : part.required) {
            auto found = part.scratchRequired.find(item->key);
            if (found == part.scratchRequired.end() || !sameConstraint(found->second, item->constraint)) return false;
        }
        return true;
    }

    static bool sameTier(const Tier &tier, const std::pair<const double, std::vector<Soft>> &now) {
        if (tier.priority != now.first || tier.items.size() != now.second.size()) return false;
        for (size_t i = 0; i < tier.items.size(); ++i)
            if (tier.items[i].key < now.second[i].key || now.second[i].key < tier.items[i].key ||
                !sameConstraint(tier.items[i].constraint, now.second[i].constraint))
                return false;
        return true;
    }

    // The required constraints are those the solver was made with: keeps the priorities above the
    // first one that changed, and solves that one and the ones below it again. NO: nothing changed.
    bool solveChangedTiers(Part &part) {
        auto next = part.optional.begin();
        size_t keep = 0;
        while (keep < part.tiers.size() && next != part.optional.end() && sameTier(part.tiers[keep], *next)) {
            ++keep;
            ++next;
        }
        if (keep == part.tiers.size() && next == part.optional.end()) return false;
        for (size_t i = part.tiers.size(); i-- > keep;)
            for (const auto &constraint : part.tiers[i].frozen) part.solver.removeConstraint(constraint);
        part.tiers.resize(keep);
        solvePriorities(part, next);
        return true;
    }

    // Adds every constraint to an empty solver in order. A required constraint that conflicts
    // with the ones added before it is broken: the layout goes on without it and the conflict is
    // logged, rather than the whole layout being abandoned.
    void solveFromScratch(Part &part, bool quiet = false) {
        part.solver.reset();
        part.tiers.clear();
        part.solved = false;
        std::map<Key, kiwi::Constraint> previouslyBroken;
        previouslyBroken.swap(part.broken);
        part.scratchRequired.clear();
        heldValues(part.scratchHeld);
        for (const Item *item : part.required) part.scratchRequired.emplace(item->key, item->constraint);
        auto addRequired = [&](const kiwi::Constraint &constraint, const Item *item) {
            if (!DarlingLayoutUnlessUnsatisfiable([&] { part.solver.addConstraint(constraint); })) {
                // The root's size is added first, to an empty solver: only a constraint of the item can conflict.
                part.broken.emplace(item->key, constraint);
                auto known = previouslyBroken.find(item->key);
                if (quiet || (known != previouslyBroken.end() && sameConstraint(known->second, constraint))) return;
                NSLog(@"Unable to simultaneously satisfy constraints. Will attempt to recover by breaking constraint %@",
                      item->source ? [item->source description] : @"(a view frame)");
            }
        };
        if (mode == LayoutMode) {
            Geometry &g = geometry.at(root);
            const kiwi::Variable held[4] = {g.x, g.y, g.width, g.height};
            // (Its place comes with the root's own constraints where those are.)
            for (int i : {2, 3, 0, 1})
                if (part.uses >> i & 1) part.solver.addConstraint(held[i] == part.scratchHeld[i]);
        }
        for (const Item *item : part.required)
            addRequired(item->constraint, item);
        solvePriorities(part, part.optional.begin());
        part.solved = true;
    }

    // Solves the optional constraints from the given priority down. Each priority is solved with
    // the higher ones fixed at what they reached: satisfied ones become required, and unsatisfied
    // ones keep the residual they were left with. Those fixes stay in the solver with their tier.
    void solvePriorities(Part &part, std::map<double, std::vector<Soft>, std::greater<double>>::const_iterator from) {
        kiwi::Solver &solver = part.solver;
        for (; from != part.optional.end(); ++from) {
            ++counts.tierSolves;
            part.tiers.push_back(Tier{from->first, from->second, {}});
            Tier &tier = part.tiers.back();
            std::vector<kiwi::Constraint> soft;
            soft.reserve(tier.items.size());
            for (const Soft &item : tier.items) {
                soft.push_back(item.constraint | 1.0);
                solver.addConstraint(soft.back());
            }
            solver.updateVariables();
            for (const Soft &item : tier.items) {
                if (satisfied(item.constraint))
                    tier.frozen.push_back(item.constraint | kiwi::strength::required);
                else
                    tier.frozen.push_back(item.constraint.expression() == item.constraint.expression().value());
            }
            for (const auto &constraint : soft) solver.removeConstraint(constraint);
            for (const auto &constraint : tier.frozen) solver.addConstraint(constraint);
        }
        solver.updateVariables();
    }

    // LB_VERIFY_LAYOUT: everything in one part, against what the parts gave.
    void compareWithWhole() {
        static unsigned passes, different;
        std::vector<std::pair<kiwi::Variable, double>> made;
        for (id item : seen) { Geometry &g = geometry.at(item); for (kiwi::Variable *v : {&g.x, &g.y, &g.width, &g.height}) made.push_back({*v, v->value()}); }
        Part all;
        for (const Item &item : required) all.required.push_back(&item);
        all.optional = optional;
        all.uses = 15;
        const DarlingLayoutSolveCounts kept = counts;
        solveFromScratch(all, true);
        counts = kept;
        size_t bad = 0, broken = all.broken.size(), brokenHere = rootPart ? rootPart->broken.size() : 0;
        for (auto &entry : parts) brokenHere += entry.second->broken.size();
        for (id item : seen) {
            Geometry &g = geometry.at(item);
            const char *names[] = {"x", "y", "width", "height"};
            kiwi::Variable *of[] = {&g.x, &g.y, &g.width, &g.height};
            for (int i = 0; i < 4; ++i)
                for (size_t k = 0; k < made.size(); ++k)
                    if (made[k].first.equals(*of[i])) {
                        if (std::fabs(made[k].second - of[i]->value()) > 1e-6 && bad++ < 4)
                            fprintf(stderr, "LB_VERIFY_LAYOUT %s %s: %g in its part, %g in the whole\n", object_getClassName(item), names[i], made[k].second, of[i]->value());
                        break;
                    }
        }
        for (auto &entry : made) entry.first.setValue(entry.second);
        ++passes;
        if (bad || broken != brokenHere) ++different;
        if (bad || broken != brokenHere || passes % 100 == 0)
            fprintf(stderr, "LB_VERIFY_LAYOUT pass %u (%u different): root %s, %zu parts, %zu variables, %zu differ, broken %zu / %zu\n", passes, different, object_getClassName(root), parts.size(), made.size(), bad, brokenHere, broken);
    }

    void applyResults() {
        // Convert every result before changing any ancestor frame.
        std::vector<std::pair<NSView *, NSRect>> frames;
        for (NSView *view : traversal) {
            if (view == root || [view translatesAutoresizingMaskIntoConstraints]) continue;
            Geometry &g = geometry.at(view);
            NSView *parent = [view superview];
            Geometry &p = geometry.at(parent);
            NSRect relative = NSMakeRect(g.x.value() - p.x.value(), g.y.value() - p.y.value(),
                                         g.width.value(), g.height.value());
            if (![parent isFlipped])
                relative.origin.y = p.height.value() - relative.origin.y - relative.size.height;
            // A clip view's bounds origin is its scroll position, which is no layout input: the view
            // it scrolls keeps its frame, or every layout pass would scroll the document back.
            // Test: tests/appkit-layout-clipview-document-keeps-frame.m
            if (![parent isKindOfClass:[NSClipView class]]) {
                relative.origin.x += [parent bounds].origin.x;
                relative.origin.y += [parent bounds].origin.y;
            }
            frames.push_back(std::make_pair(view, relative));
        }
        NSMutableArray *keep = [NSMutableArray arrayWithCapacity:frames.size()];
        for (auto &entry : frames) [keep addObject:entry.first];
        for (auto &entry : frames) {
            // The frames set here are the result of this pass, not new input to the next one.
            NSView *previous = viewBeingPlaced;
            viewBeingPlaced = entry.first;
            NSRect before = [entry.first frame];
            @try {
                [entry.first setFrame:entry.second];
            } @finally {
                viewBeingPlaced = previous;
            }
            ViewReads &reads = geometry.at(entry.first).reads;
            reads.placed = true;
            reads.applied = [entry.first frame];
            // QUIRK: the superview's -layout runs after a pass gave a view that translates no autoresizing mask a
            // new frame, also when nothing else marked the superview. Not documented. Evidence (tier 2): black-box
            // observation on macOS 26.1, P22 prints only frames: a document view with only minimum-size constraints
            // is at the host's size after every pass when the host's -layout sets it (idle, document-layout and
            // sibling-constraint passes included), and at the 200 x 200 minimum when nothing does. That the host's
            // -layout is what runs after each pass is inferred from those frames, not counted. The test passes on
            // macOS 26.7.3 and Mac OS X 10.14.4 (x86_64).
            // Test: tests/appkit-layout-superview-layout-after-solve.m
            if (!NSEqualRects(before, [entry.first frame]))
                [[entry.first superview] _solverMovedSubview];
        }
        for (NSLayoutGuide *guide : guides) {
            NSView *owner = [guide owningView];
            if (owner == nil || !seen.count(owner)) continue;
            Geometry &g = geometry.at(guide), &p = geometry.at(owner);
            NSRect relative = NSMakeRect(g.x.value() - p.x.value(), g.y.value() - p.y.value(), g.width.value(), g.height.value());
            if (![owner isFlipped])
                relative.origin.y = p.height.value() - relative.origin.y - relative.size.height;
            [guide setFrame:relative];
        }
    }
};
}

@interface _NSViewLayoutEngines : NSObject {
@public
    Engine *layout;
    Engine *fit;
    uint64_t generations[2];
    // The address of the view, for its record (the name and type are those of the base build, whose class layout is kept).
    uint64_t windowFitStructural;
}
@end

@implementation _NSViewLayoutEngines
- (void) dealloc {
    pthread_mutex_lock(&recordLock);
    records().remove((NSView *)(uintptr_t)windowFitStructural);
    pthread_mutex_unlock(&recordLock);
    delete layout;
    delete fit;
    [super dealloc];
}
@end

static char layoutEnginesKey;

static _NSViewLayoutEngines *layoutEngines(NSView *view, bool create) {
    _NSViewLayoutEngines *engines = objc_getAssociatedObject(view, &layoutEnginesKey);
    if (engines == nil && create) {
        engines = [[_NSViewLayoutEngines alloc] init];
        engines->windowFitStructural = (uint64_t)(uintptr_t)view;
        pthread_mutex_lock(&recordLock);
        records().add(view);
        pthread_mutex_unlock(&recordLock);
        objc_setAssociatedObject(view, &layoutEnginesKey, engines, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        [engines release];
    }
    return engines;
}

static void registerView(NSView *view) { layoutEngines(view, true); }

// The view's engine of the given kind, or a temporary one (deleted by the caller) when the
// persistent one is in the middle of a pass further up the stack.
static Engine *engineFor(NSView *view, Engine::Mode mode, bool *temporary) {
    _NSViewLayoutEngines *engines = layoutEngines(view, true);
    Engine *&engine = mode == Engine::LayoutMode ? engines->layout : engines->fit;
    if (engine == nullptr)
        engine = new Engine(mode);
    *temporary = engine->busy;
    return engine->busy ? new Engine(mode) : engine;
}

void DarlingLayoutInputsChangedInWindow(NSWindow *window) {
    uint64_t generation = __atomic_add_fetch(&layoutGeneration, 1, __ATOMIC_RELAXED);
    advance(&structuralGeneration, generation);
    (void)window; // the view that changed says which problem it belongs to (DarlingLayoutViewChanged)
}

uint64_t DarlingLayoutLastGeneration(NSView *root, DarlingLayoutKind kind) {
    _NSViewLayoutEngines *engines = layoutEngines(root, false);
    return engines ? engines->generations[kind] : 0;
}

void DarlingLayoutSetLastGeneration(NSView *root, DarlingLayoutKind kind, uint64_t generation) {
    layoutEngines(root, true)->generations[kind] = generation;
}

DarlingLayoutSolveCounts DarlingLayoutSolveStatistics(NSView *root, DarlingLayoutKind kind) {
    _NSViewLayoutEngines *engines = layoutEngines(root, false);
    Engine *engine = engines ? (kind == DarlingLayoutKindLayout ? engines->layout : engines->fit) : nullptr;
    DarlingLayoutSolveCounts none = {0, 0, 0, 0};
    return engine ? engine->solveCounts() : none;
}

static Record recordOf(NSView *view) {
    pthread_mutex_lock(&recordLock);
    Record *r = records().find(view);
    Record copy = r ? *r : Record();
    pthread_mutex_unlock(&recordLock);
    return copy;
}

// Whether the problem of the root itself (without the islands in it) has to be solved again.
static bool problemNeeded(NSView *root, _NSViewLayoutEngines *engines, DarlingLayoutKind kind, const Record &record) {
    Engine *engine = engines ? (kind == DarlingLayoutKindLayout ? engines->layout : engines->fit) : nullptr;
    if (engine == nullptr) return true;
    uint64_t last = engines->generations[kind];
    if (record.changed > last || __atomic_load_n(&everywhereGeneration, __ATOMIC_RELAXED) > last) return true;
    return record.invalidated > last && !engine->intrinsicSizesUnchanged(root, last);
}

BOOL DarlingLayoutPassNeeded(NSView *root, DarlingLayoutKind kind) {
    uint64_t current = DarlingLayoutGeneration();
    _NSViewLayoutEngines *engines = layoutEngines(root, false);
    uint64_t last = engines ? engines->generations[kind] : 0;
    if (last == current)
        return NO;
    Record record = recordOf(root);
    if (problemNeeded(root, engines, kind, record) || (kind == DarlingLayoutKindLayout && record.below > last))
        return YES;
    engines->generations[kind] = current;
    return NO;
}

BOOL DarlingLayoutViewAnswersAsRead(NSView *view, NSView *root) {
    // The problem the view is an item of.
    NSView *owner = root;
    for (NSView *v = [view superview]; v != nil && v != root; v = [v superview])
        if (recordOf(v).island) { owner = v; break; }
    _NSViewLayoutEngines *engines = layoutEngines(owner, false);
    return engines != nil && engines->layout != nullptr && engines->layout->answerOf(view) == Engine::Same;
}

NSSize DarlingLayoutFittingSize(NSView *root) {
    bool temporary;
    Engine *engine = engineFor(root, Engine::FitMode, &temporary);
    NSSize result = NSZeroSize;
    std::string message;
    if (!DarlingLayoutUnlessException([&] {
            engine->fit(root, NSZeroSize, NSLayoutPriorityFittingSizeCompression, false, &result);
        }, &message)) {
        NSLog(@"Unable to simultaneously satisfy constraints: %s", message.c_str());
        result = NSZeroSize;
    }
    if (temporary) delete engine;
    else engine->forgetReads();
    return result;
}

// Whether the latest change below the root is in one of the islands of its problem. A pass for a view in between can take a view
// for an island that is none for this root (a constraint held further up reaches into it); a change in there is noted as one below
// an island, but it is this problem's own.
static bool changeIsInIslands(Engine *engine, uint64_t below) {
    bool found = false;
    pthread_mutex_lock(&recordLock);
    for (NSView *view : engine->islands)
        if (Record *r = records().find(view))
            if (r->changed == below || r->invalidated == below || r->below == below) { found = true; break; }
    pthread_mutex_unlock(&recordLock);
    return found;
}

// Solves the problem of the root if it has to be, then those of its islands. Returns NO when an island turned out to be none.
static BOOL runProblem(NSView *root, bool island) {
    bool temporary;
    Engine *engine = engineFor(root, Engine::LayoutMode, &temporary);
    _NSViewLayoutEngines *engines = layoutEngines(root, true);
    uint64_t last = engines->generations[DarlingLayoutKindLayout], generation = DarlingLayoutGeneration();
    Record record = recordOf(root);
    bool own = temporary || !NSEqualSizes([root bounds].size, engine->laidOutSize) ||
               problemNeeded(root, engines, DarlingLayoutKindLayout, record) ||
               (record.below > last && !changeIsInIslands(engine, record.below));
    static int traceOwn = -1;
    if (traceOwn < 0) traceOwn = getenv("LB_TRACE_PASSES") != NULL;
    if (own && traceOwn)
        fprintf(stderr, "LB_OWN %s last %llu changed %llu invalidated %llu below %llu size %d\n", object_getClassName(root), (unsigned long long)last, (unsigned long long)record.changed, (unsigned long long)record.invalidated, (unsigned long long)record.below, !NSEqualSizes([root bounds].size, engine->laidOutSize));
    if (own) {
        ++(island ? islandPasses : outerPasses);
        std::string message;
        if (!DarlingLayoutUnlessException([&] { engine->layout(root, island); }, &message))
            NSLog(@"Unable to simultaneously satisfy constraints: %s", message.c_str());
        if (island && engine->escapes) {
            pthread_mutex_lock(&recordLock);
            if (Record *r = records().find(root)) { r->refused = true; r->island = false; }
            pthread_mutex_unlock(&recordLock);
            if (temporary) delete engine;
            return NO;
        }
    } else
        ++(island ? islandSkips : outerSkips);
    // The views may go while the frames of others are set.
    std::vector<NSView *> islands(engine->islands);
    if (temporary) delete engine;
    BOOL good = YES;
    if (own || record.below > last || record.changed > last) {
        for (NSView *view : islands) {
            pthread_mutex_lock(&recordLock);
            bool there = records().find(view) != nullptr;
            pthread_mutex_unlock(&recordLock);
            if (!there) continue; // gone while the frames of others were set
            NSView *kept = [view retain];
            if ([kept superview] != nil && !runProblem(kept, true)) {
                good = NO; // its contents belong to this problem now: solved again in the next turn
                _NSViewLayoutEngines *mine = temporary ? nil : layoutEngines(root, false);
                if (mine != nil && mine->layout != nullptr) mine->layout->laidOutSize = NSMakeSize(-1, -1);
            }
            [kept release];
        }
    }
    if (!temporary) engines->generations[DarlingLayoutKindLayout] = generation;
    return good;
}

void DarlingLayoutSubtree(NSView *root) {
    // An island a constraint leads out of is refused and part of the outer problem from then on: solved again at once.
    for (int turn = 0; turn < 4 && !runProblem(root, false); ++turn)
        if (Engine *engine = layoutEngines(root, true)->layout) engine->laidOutSize = NSMakeSize(-1, -1);
    static int trace = -1;
    if (trace < 0) trace = getenv("LB_TRACE_LAYOUT") != NULL;
    static uint64_t calls;
    if (trace && ++calls % 50 == 0)
        fprintf(stderr, "LB_LAYOUT calls %llu outer %llu skipped %llu islands %llu skipped %llu\n", (unsigned long long)calls,
                (unsigned long long)outerPasses, (unsigned long long)outerSkips, (unsigned long long)islandPasses, (unsigned long long)islandSkips);
}

NSSize DarlingLayoutPreferredSize(NSView *root, NSSize currentSize) {
    bool temporary;
    Engine *engine = engineFor(root, Engine::FitMode, &temporary);
    NSSize result = currentSize;
    // The layout pass that follows reports the unsatisfiable constraints.
    if (!DarlingLayoutUnlessException([&] {
            if (!engine->fit(root, currentSize, NSLayoutPriorityWindowSizeStayPut, true, &result))
                result = currentSize;
        }, nullptr))
        result = currentSize;
    if (temporary) delete engine;
    return result;
}
