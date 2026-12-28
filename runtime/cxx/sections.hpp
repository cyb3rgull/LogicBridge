#pragma once
#include <mutex>
#include <vector>
#include <algorithm>
namespace lb_eh {
using U=std::uintptr_t;
struct Sections { U header,dwarf,dwarfLength,compact,compactLength; };
struct Image {void *key; U begin,length; Sections sections;};
struct Table {std::mutex mutex; std::vector<Image> list;};
inline Table& table(){static Table t;return t;}
template<class Segments,class Records>
void add(void* key,const Segments& mapped,const Records& records,std::intptr_t slide){
    for(auto& seg:mapped) if(seg.name=="__TEXT"){
        Image row{key,seg.address,seg.size,{seg.address,0,0,0,0}};
        for(auto& s:records){
            U addr=s.address+U(slide);
            if(s.segment_name!="__TEXT" || addr<seg.address ||
               addr-seg.address>seg.size || s.size>seg.size-(addr-seg.address))continue;
            if(s.section_name=="__eh_frame"){row.sections.dwarf=addr;row.sections.dwarfLength=s.size;}
            if(s.section_name=="__unwind_info"){row.sections.compact=addr;row.sections.compactLength=s.size;}
        }
        auto& t=table();std::lock_guard lock(t.mutex);t.list.push_back(row);return;
    }
}
inline void removeImage(void* key){
    auto& t=table();std::lock_guard lock(t.mutex);
    std::erase_if(t.list,[&](auto& i){return i.key==key;});
}
inline DARLING_HOST_GUEST_ABI bool find(void* pc,Sections* out){
    if(!out)return false;
    auto& t=table();std::lock_guard lock(t.mutex);
    for(auto& r:t.list) if(U(pc)-r.begin<r.length){*out=r.sections;return true;}
    return false;
}
inline DARLING_HOST_GUEST_ABI void zero(void* p,size_t n){if(n)std::memset(p,0,n);}
inline DARLING_HOST_GUEST_ABI void* aligned(size_t alignment,size_t bytes){
    if(!alignment || (alignment&(alignment-1)) || alignment>16){
        darling::windows_host::DarwinErrno::Set(22);return nullptr;
    }
    return darling_windows_malloc(bytes);
}
template<auto Fn> struct SysV;
template<class R, class... A, R(*Fn)(A...)> struct SysV<Fn> {
    static DARLING_HOST_GUEST_ABI R invoke(A... args){return Fn(args...);}
};
inline U resolve(const char* name){
#define LB_POSIX(n) if(!strcmp(name,"_" #n)) return U(&SysV<&darling_windows_##n>::invoke)
    LB_POSIX(pthread_mutex_lock);
    LB_POSIX(pthread_mutex_unlock);
    LB_POSIX(pthread_cond_wait);
    LB_POSIX(pthread_cond_broadcast);
    LB_POSIX(pthread_mach_thread_np);
    LB_POSIX(pthread_rwlock_rdlock);
    LB_POSIX(pthread_rwlock_wrlock);
    LB_POSIX(pthread_rwlock_unlock);
    LB_POSIX(setenv);
    LB_POSIX(unsetenv);
    LB_POSIX(memset);
    LB_POSIX(memmove);
    LB_POSIX(memcmp);
    LB_POSIX(strlen);
    LB_POSIX(strcmp);
    LB_POSIX(dlopen);
    LB_POSIX(dlsym);
#undef LB_POSIX
    if(!strcmp(name,"__dyld_find_unwind_sections"))return U(&find);
    if(!strcmp(name,"___bzero"))return U(&zero);
    if(!strcmp(name,"_aligned_alloc"))return U(&aligned);
    return 0;
}
}
