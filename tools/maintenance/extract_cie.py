import re
import sys

def extract_array(text, array_name):
    # Regex to find: const Float array_name[...] = { ... };
    pattern = r"const Float " + array_name + r"\[\w+\]\s*=\s*{(.*?)};"
    match = re.search(pattern, text, re.DOTALL)
    if not match:
        print(f"Failed to find {array_name}")
        sys.exit(1)
    
    # Extract the inner contents, remove line breaks and split by comma
    content = match.group(1).replace('\n', ' ')
    tokens = [t.strip() for t in content.split(',') if t.strip()]
    return tokens

def main():
    pbrt_path = "pbrt-v4/src/pbrt/util/spectrum.cpp"
    with open(pbrt_path, "r") as f:
        text = f.read()
    
    cie_lambda = extract_array(text, "CIE_lambda")
    cie_x = extract_array(text, "CIE_X")
    cie_y = extract_array(text, "CIE_Y")
    cie_z = extract_array(text, "CIE_Z")
    
    # We want these in a Swift file
    swift_code = f"""import Foundation

public let nCIESamples = 471

public let CIE_lambda: [Float] = [
    {', '.join(cie_lambda)}
]

public let CIE_X: [Float] = [
    {', '.join(cie_x)}
]

public let CIE_Y: [Float] = [
    {', '.join(cie_y)}
]

public let CIE_Z: [Float] = [
    {', '.join(cie_z)}
]
"""
    output_path = "Sources/mac_pbrt/Core/Spectral/Color.swift"
    with open(output_path, "w") as f:
        f.write(swift_code)
    
    print("Successfully extracted CIE arrays to Color.swift")

if __name__ == "__main__":
    main()
