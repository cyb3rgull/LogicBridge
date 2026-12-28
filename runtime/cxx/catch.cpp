#include <stdexcept>
extern "C" void raise_object();
extern "C" void raise_code(int);
extern "C" int cleanup_count();
static volatile int destroyed;
struct Guard { ~Guard(){destroyed=destroyed+1;} };
int main(){
  for(int n=1;n<=4;n++) {
    try {Guard g; raise_code(30+n); return 1;}
    catch(int value){ if (value!=30+n || destroyed!=n || cleanup_count()!=n) return 2; }
    catch(...){return 3;}
  }
  try {
    try { Guard g; raise_object(); return 4; }
    catch (const std::runtime_error& e) {
      if (__builtin_strcmp(e.what(),"bridge")!=0) return 5;
      throw;
    }
  } catch (const std::exception& e) {
      if (cleanup_count()!=5 || destroyed!=5 || __builtin_strcmp(e.what(),"bridge")) return 6;
      return 71;
  } catch (...) {return 7;}
  return 8;
}
