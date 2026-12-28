"""shader.py: a shader library of our own for the test packages (one fragment that paints a colour), in the container that air2hlsl.py reads."""
import os, struct, llvmlite.binding as l
ir = '''target triple = "air64-apple-macosx14.0.0"
define <4 x float> @plain() { ret <4 x float> <float 1.0, float 0.5, float 0.25, float 1.0> }
!air.fragment = !{!0}
!0 = !{ptr @plain, !1, !3}
!1 = !{!2}
!2 = !{!"air.render_target", i32 0, i32 0, !"air.arg_type_name", !"float4"}
!3 = !{}
'''
b = l.parse_assembly(ir).as_bitcode(); open(os.path.join(os.path.dirname(os.path.abspath(__file__)), 'shader.metallib'), 'wb').write(b'MTLB' + (b if b[:4] == b'\xde\xc0\x17\x0b' else struct.pack('<5I', 0x0B17C0DE, 0, 20, len(b), 0) + b)); print(len(b))
