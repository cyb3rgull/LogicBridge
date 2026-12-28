// ABI guest. This is C compiled to Mach-O, no Swift stdlib linked.
typedef unsigned long Word;
extern void swift_once(Word*, void (*)(void*), void*);
extern void* swift_slowAlloc(Word, Word);
extern void swift_slowDealloc(void*, Word, Word);
static Word first, second;
static int count, result;
static void nested(void* context) { ++count; result += *(int*)context; }
static void outer(void* context) {
    ++count;
    result = *(int*)context;
    swift_once(&second,nested,context);
}
extern void *swift_getObjCClassFromMetadata(const void *);
extern void swift_deletedMethodError(void);
int main(int argc,char **argv) {
    if (argc>1 && argv[1][0]==100) {swift_deletedMethodError();return 88;}
    Word cls[5]={(Word)&first,0,0,0,0}, wrapper[2]={0x305,(Word)cls};
    if (swift_getObjCClassFromMetadata(0) ||
        swift_getObjCClassFromMetadata(cls)!=cls ||
        swift_getObjCClassFromMetadata(wrapper)!=cls) return 4;
    int a=19, b=31;
    swift_once(&first,outer,&a);
    swift_once(&first,outer,&b);
    swift_once(&second,nested,&b);
    if (count != 2 || result != 38 || first != ~0UL || second != ~0UL) return 1;
    const Word masks[]={0,7,15,31,63,4095,~0UL};
    for (int i=0;i<7;i++) {
        Word n = i ? 93 : 0;
        Word mask = masks[i];
        volatile unsigned char* p = swift_slowAlloc(n,mask);
        if (!p || ((Word)p & (mask==~0UL || mask<15 ? 15 : mask))) return 2;
        for (Word j=0;j<n;j++) p[j]=(unsigned char)(i+j);
        for (Word j=0;j<n;j++) if(p[j]!=(unsigned char)(i+j)) return 3;
        swift_slowDealloc((void*)p,n,mask>15 ? ~0UL : mask);
    }
    return 57;
}
