#include "lb_nn.h"
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
int main(int c,char**v){ for(int i=1;i<c;i++){ FILE*f=fopen(v[i],"rb"); fseek(f,0,2); long n=ftell(f); rewind(f); char*t=malloc(n+1); fread(t,1,n,f); t[n]=0; fclose(f); char d[4096]; strcpy(d,v[i]); *strrchr(d,'/')=0; lbnn_graph*g=lbnn_read_mil(t,n,d); const char*r=g?lbnn_reason(g):"null"; printf("%s | %s | in %d out %d mem %zu\n", strstr(v[i],"Resources/")+10, r?r:"OK", g&&!r?lbnn_inputs(g):-1, g&&!r?lbnn_outputs(g):-1, g&&!r?lbnn_memory(g):0);} }
