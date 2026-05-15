import re
from pathlib import Path

repo_root = Path(__file__).resolve().parents[2]
file_path = repo_root / 'Sources/mac_pbrt/Shaders/Kernels.metal'
with file_path.open('r') as f:
    content = f.read()

start_idx = content.find('kernel void shade_surface(')
if start_idx == -1:
    print("Could not find start")
    exit(1)

def find_matching_brace(s, start):
    count = 0
    in_string, in_comment = False, False
    i = start
    while i < len(s):
        if not in_string and not in_comment:
            if s[i] == '{': count += 1
            elif s[i] == '}':
                count -= 1
                if count == 0: return i
            elif s[i] == '"': in_string = True
            elif s[i:i+2] == '//': in_comment = True
            elif s[i:i+2] == '/*': in_comment = True
        elif in_string:
            if s[i] == '"' and s[i-1] != '\\': in_string = False
        elif in_comment:
            if s[i] == '\n': in_comment = False
            elif s[i-2:i] == '*/': in_comment = False
        i += 1
    return -1

brace_start = content.find('{', start_idx)
end_idx = find_matching_brace(content, brace_start)
if end_idx == -1:
    print("Could not find end")
    exit(1)

func_body = content[start_idx:end_idx+1]

# Split keys
k_mirror = '    if (mat.type == 1) { // Mirror'
k_glass = '} else if (mat.type == 2) { // Glass / Dielectric (PBRT-like smooth + rough sampling)'
k_thin = '} else if (mat.type == 5) { // ThinDielectric (PBRT ThinDielectricBxDF)'
k_metal = '} else if (mat.type == 3) { // Metal'
k_plastic = '} else if (mat.type == 4 || mat.type == 7) { // Plastic / CoatedDiffuse (explicit split behavior)'
k_hair = '} else if (mat.type == 6) { // Hair'
k_matte = '} else {'

header_part = func_body[:func_body.find(k_mirror)]

i_mirror = func_body.find(k_mirror)
i_glass = func_body.find(k_glass)
i_thin = func_body.find(k_thin)
i_metal = func_body.find(k_metal)
i_plastic = func_body.find(k_plastic)
i_hair = func_body.find(k_hair)
i_matte = func_body.find(k_matte)

# Extract blocks
b_mirror = func_body[i_mirror + len(k_mirror) : i_glass]
b_glass = func_body[i_glass + len(k_glass) : i_thin]
b_thin  = func_body[i_thin + len(k_thin) : i_metal]
b_metal = func_body[i_metal + len(k_metal) : i_plastic]
b_plastic = func_body[i_plastic + len(k_plastic) : i_hair]
b_hair = func_body[i_hair + len(k_hair) : i_matte]
b_matte = func_body[i_matte + len(k_matte) : -2] # excluding closing brace

def make_func(name, body):
    # rename kernel void shade_surface( to kernel void name(
    new_header = header_part.replace('kernel void shade_surface(', f'kernel void {name}(')
    return new_header.rstrip() + body.rstrip() + '\n}\n\n'

new_kernels = ""
new_kernels += make_func("shade_surface_mirror", b_mirror)
# For glass, we combine 2 and 5 since we dispatch both to the glass queue!
new_kernels += make_func("shade_surface_glass", '\n    if (mat.type == 2) {' + b_glass + '} else if (mat.type == 5) {' + b_thin + '\n    }')
new_kernels += make_func("shade_surface_metal", b_metal)
new_kernels += make_func("shade_surface_plastic_coated", b_plastic)
new_kernels += make_func("shade_surface_hair", b_hair)
new_kernels += make_func("shade_surface_matte", b_matte)

new_content = content[:start_idx] + new_kernels + content[end_idx+1:]

new_file_path = Path(str(file_path) + '.new')
with new_file_path.open('w') as f:
    f.write(new_content)

print(f"File processed and saved to {new_file_path}")
