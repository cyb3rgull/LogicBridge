#include <zlib.h>
#include <bzlib.h>
#include <string.h>
int main(void){
 static unsigned char input[8192],out[16384],back[8192];
 for(int i=0;i<8192;i++)input[i]=(i*i+i/17)&255;
 unsigned long n=sizeof out,m=sizeof back;
 if(crc32(0,(const unsigned char*)"123456789",9)!=0xcbf43926UL)return 1;
 if(compress2(out,&n,input,sizeof input,6)||uncompress(back,&m,out,n)||m!=sizeof input||memcmp(input,back,m))return 2;
 unsigned b=sizeof out,c=sizeof back;
 memset(back,0,sizeof back);
 if(BZ2_bzBuffToBuffCompress((char*)out,&b,(char*)input,sizeof input,1,0,30))return 3;
 if(BZ2_bzBuffToBuffDecompress((char*)back,&c,(char*)out,b,0,0)||c!=sizeof input||memcmp(input,back,c))return 4;
 return 77;
}
