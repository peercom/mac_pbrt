import re
from pathlib import Path

repo_root = Path(__file__).resolve().parents[2]
input_file = repo_root / 'pbrt-v4/src/pbrt/util/spectrum.cpp'
output_file = repo_root / 'Sources/mac_pbrt/Core/Spectra.swift'

with input_file.open('r') as f:
    content = f.read()

# Try to find all the metal spectra maps
# E.g. const Float Ag_eta[] = { 298.7590026855469, 0.4491740... };
pattern = re.compile(r'const Float ([a-zA-Z0-9_]+)\[\s*\]\s*=\s*\{([\s\S]*?)\};')

swift_code = [
    "import Foundation",
    "",
    "/// Precomputed spectral assets from pbrt-v4 containing complex IORs for metals.",
    "/// Data is structured as flat arrays of [wavelength, value, wavelength, value...]",
    "public struct Spectra {",
    "    public static let namedSpectra: [String: [Float]] = ["
]

matches = pattern.findall(content)
for name, data in matches:
    # Filter for metals and glass only, we don't need the camera sensor CIEs
    if name.startswith('Ag_') or name.startswith('Al_') or name.startswith('Au_') or \
       name.startswith('Cu_') or name.startswith('CuZn_') or name.startswith('MgO_') or \
       name.startswith('TiO2_') or name.startswith('Glass') or name.startswith('CIE_'):
       
       # format the swift key
       if name.endswith("_eta"):
           key_name = name.replace("_eta", "")
           key_name = f"metal-{key_name}-eta"
       elif name.endswith("_k"):
           key_name = name.replace("_k", "")
           key_name = f"metal-{key_name}-k"
       elif name.startswith("Glass"):
           key_name = name.replace("_eta", "")
           key_name = f"glass-{key_name.replace('Glass', '')}"
       else:
           continue

       # clean up the C++ array string to be swift array
       clean_data = ' '.join(data.split())
       
       swift_code.append(f'        "{key_name}": [\n            {clean_data}\n        ],')

swift_code.append("    ]")
swift_code.append("}")

with output_file.open('w') as f:
    f.write('\n'.join(swift_code))

print("Successfully written Spectra.swift!")
