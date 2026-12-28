# gen.sh: makes SwiftUI/ from the R526 sources, the two patches and the new files (Nodes.src.swift, Damage.src.swift)
cd $(dirname $0)/SwiftUI && cp ../Nodes.src.swift Nodes.swift && cp ../Damage.src.swift Damage.swift && python3 ../patch1.py >/dev/null && python3 ../patch2.py && python3 ../patch3.py && python3 ../patch4.py
