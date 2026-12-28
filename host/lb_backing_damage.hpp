#pragma once
#include <algorithm>
#include <cstdint>
#include <cstring>
#include <vector>

// The Win32 backend may mark the whole backing store dirty even when only
// part of a toolbar changed. Compare CPU pixels before queuing the D3D copy.
// The source belongs to the guest and is never retained.
namespace lb_winsrv {
struct DirtyPixels {
    int left,top,right,bottom;
    bool empty() const { return left>=right || top>=bottom; }
};
class BackingDamage {
    int width=0,height=0;
    int seenWidth=0,seenHeight=0; // the size of the last whole image that was not kept
    std::vector<std::uint8_t> pixels;
public:
    void reset() { width=height=seenWidth=seenHeight=0; std::vector<std::uint8_t>().swap(pixels); }
    DirtyPixels update(const std::uint8_t* src,int w,int h,std::size_t pitch,DirtyPixels area) {
        const std::size_t row=std::size_t(w)*4;
        if (width!=w || height!=h) {
            // A partial upload cannot initialize a previously unknown image.
            if (area.left || area.top || area.right!=w || area.bottom!=h) return area;
            // Nor is the first one of a size kept: while a window's edge is dragged every image has another.
            if (seenWidth!=w || seenHeight!=h) { reset(); seenWidth=w; seenHeight=h; return area; }
            pixels.resize(row*h);
            width=w; height=h;
            for(int y=0;y<h;y++) std::memcpy(pixels.data()+y*row,src+y*pitch,row);
            return area;
        }
        DirtyPixels changed{w,h,0,0};
        for(int y=area.top;y<area.bottom;y++) {
            const auto* a=src+y*pitch;
            auto* b=pixels.data()+y*row;
            int l=area.left,r=area.right;
            if (!std::memcmp(a+4*l,b+4*l,4*(r-l))) continue;
            // Only search outside the columns already known to be dirty.
            while (l<changed.left && l<r && !std::memcmp(a+4*l,b+4*l,4)) ++l;
            while (r>changed.right && r>l && !std::memcmp(a+4*r-4,b+4*r-4,4)) --r;
            std::memcpy(b+4*l,a+4*l,4*(r-l));
            changed.left=(std::min)(changed.left,l);
            changed.top=(std::min)(changed.top,y);
            changed.right=(std::max)(changed.right,r);
            changed.bottom=y+1;
        }
        return changed.empty()?DirtyPixels{}:changed;
    }
};
}
