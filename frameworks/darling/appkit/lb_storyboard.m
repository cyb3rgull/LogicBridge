// LogicBridge: storyboard segue templates (private AppKit classes that compiled storyboards archive).
//
// NSStoryboardEmbedSegueTemplate is what a container view's "embed" relationship compiles to. Its archive holds the
// trigger and the storyboard identifier of the controller to embed; three outlets are connected when the nibs load:
// `controller` (the containing view controller) and `storyboard` in the scene nib, `containerView` in the view's nib.
// When all three are known, the destination controller is instantiated, made a child of `controller`, and its view
// fills the container view. Behaviour as documented for embed segues; the archive keys were read from Logic's nibs.
#import <AppKit/AppKit.h>

@interface NSStoryboardEmbedSegueTemplate : NSObject <NSCoding> {
    NSString *_trigger;
    NSString *_identifier;
    NSString *_destinationControllerIdentifier;
    NSView *_containerView;
    NSViewController *_controller; // not retained: the controller owns the template
    NSStoryboard *_storyboard;
    BOOL _performed;
}
@end

@implementation NSStoryboardEmbedSegueTemplate

- (instancetype)initWithCoder:(NSCoder *)coder
{
    if ((self = [super init]) != nil) {
        _trigger = [[coder decodeObjectForKey:@"NSTrigger"] copy];
        _identifier = [[coder decodeObjectForKey:@"NSIdentifier"] copy];
        _destinationControllerIdentifier = [[coder decodeObjectForKey:@"NSDestinationControllerIdentifier"] copy];
        _containerView = [[coder decodeObjectForKey:@"NSContainerView"] retain];
    }
    return self;
}

- (void)encodeWithCoder:(NSCoder *)coder
{
    [coder encodeObject:_trigger forKey:@"NSTrigger"];
    [coder encodeObject:_identifier forKey:@"NSIdentifier"];
    [coder encodeObject:_destinationControllerIdentifier forKey:@"NSDestinationControllerIdentifier"];
    [coder encodeObject:_containerView forKey:@"NSContainerView"];
}

- (void)dealloc
{
    [_trigger release];
    [_identifier release];
    [_destinationControllerIdentifier release];
    [_containerView release];
    [_storyboard release];
    [super dealloc];
}

- (void)_performIfReady
{
    if (_performed || _controller == nil || _containerView == nil || _destinationControllerIdentifier == nil)
        return;
    NSStoryboard *storyboard = _storyboard != nil ? _storyboard : [_controller storyboard];
    if (storyboard == nil)
        return;
    _performed = YES;
    id destination = [storyboard instantiateControllerWithIdentifier:_destinationControllerIdentifier];
    if (![destination isKindOfClass:[NSViewController class]]) {
        NSLog(@"NSStoryboardEmbedSegueTemplate: %@ is not a view controller (%@)", _destinationControllerIdentifier, [destination class]);
        return;
    }
    NSStoryboardSegue *segue = [[[NSStoryboardSegue alloc] initWithIdentifier:(_identifier != nil ? _identifier : @"")
                                                                       source:_controller
                                                                  destination:destination] autorelease];
    [_controller prepareForSegue:segue sender:_controller];
    [_controller addChildViewController:destination];
    NSView *view = [(NSViewController *)destination view];
    [view setTranslatesAutoresizingMaskIntoConstraints:YES];
    [view setFrame:[_containerView bounds]];
    [view setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
    [_containerView addSubview:view];
}

- (NSView *)containerView { return _containerView; }
- (void)setContainerView:(NSView *)view
{
    [view retain];
    [_containerView release];
    _containerView = view;
    [self _performIfReady];
}

- (NSViewController *)controller { return _controller; }
- (void)setController:(NSViewController *)controller
{
    _controller = controller;
    [self _performIfReady];
}

- (NSStoryboard *)storyboard { return _storyboard; }
- (void)setStoryboard:(NSStoryboard *)storyboard
{
    [storyboard retain];
    [_storyboard release];
    _storyboard = storyboard;
    [self _performIfReady];
}

- (NSString *)identifier { return _identifier; }
- (NSString *)destinationControllerIdentifier { return _destinationControllerIdentifier; }

@end
