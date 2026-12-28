"""scalars.py: accessors for unsigned scalar properties; a structure's accessors are the class's own (the Auto Sampler's instrument has such a property)"""
import pathlib
p=pathlib.Path(__file__).parent/'NSEntityDescription.m'; s=p.read_text()
def e(a,b,c=1):
    global s
    assert s.count(a)==c,(a[:50],s.count(a)); s=s.replace(a,b)
e('''SCALAR_ACCESSORS(Float, float,''','''SCALAR_ACCESSORS(UChar, unsigned char, unsignedCharValue, numberWithUnsignedChar)
SCALAR_ACCESSORS(UShort, unsigned short, unsignedShortValue, numberWithUnsignedShort)
SCALAR_ACCESSORS(UInt, unsigned int, unsignedIntValue, numberWithUnsignedInt)
SCALAR_ACCESSORS(ULong, unsigned long, unsignedLongValue, numberWithUnsignedLong)
SCALAR_ACCESSORS(ULongLong, unsigned long long, unsignedLongLongValue, numberWithUnsignedLongLong)
SCALAR_ACCESSORS(Float, float,''')
e('''        (IMP)getFloat, (IMP)setFloat,''','''        (IMP)getUChar, (IMP)setUChar, (IMP)getUShort, (IMP)setUShort, (IMP)getUInt, (IMP)setUInt,
        (IMP)getULong, (IMP)setULong, (IMP)getULongLong, (IMP)setULongLong,
        (IMP)getFloat, (IMP)setFloat,''')
e('''                ACCESSOR_CASE('f', Float, float);''','''                ACCESSOR_CASE('C', UChar, unsigned char);
                ACCESSOR_CASE('S', UShort, unsigned short);
                ACCESSOR_CASE('I', UInt, unsigned int);
                ACCESSOR_CASE('L', ULong, unsigned long);
                ACCESSOR_CASE('Q', ULongLong, unsigned long long);
                ACCESSOR_CASE('f', Float, float);''')
e('''                default: [NSException raise:NSInvalidArgumentException format:@"Unsupported managed property ABI."];
''','''                default: break; // a structure: Core Data makes no accessor either, the class has its own (or there is none, and a call says so)
''')
e('const char *encoding = NULL;','const char *encoding = "";')
e('#import <ctype.h>','#import <ctype.h>\n#include <stdio.h>\n#include <stdlib.h>')
e('''            NSString *getTypes = [''','''            if (get == NULL && getenv("LB_TRACE_COREDATA")) fprintf(stderr, "LB_COREDATA no accessor for %s (%c) of %s\\n", [name UTF8String], type, class_getName(managedClass));
            NSString *getTypes = [''')
e('''            appendMethodToList(managedClass, getter, get, [getTypes UTF8String], &selector);''','''            if (get != NULL) {
            appendMethodToList(managedClass, getter, get, [getTypes UTF8String], &selector);''')
e('''            appendMethodToList(managedClass, [@"primitive" string''','''            }
            appendMethodToList(managedClass, [@"primitive" string''')
p.write_text(s)
