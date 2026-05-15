import sys
from pathlib import Path

repo_root = Path(__file__).resolve().parents[2]
kernel_path = repo_root / 'Sources/mac_pbrt/Shaders/Kernels.metal'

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

def extract_body(file_path):
    with open(file_path, 'r') as f:
        content = f.read()

    start_idx = content.find('kernel void shade_surface(')
    if start_idx == -1: return None
    brace_start = content.find('{', start_idx)
    end_idx = find_matching_brace(content, brace_start)
    return content, start_idx, end_idx, content[start_idx:end_idx+1], content[:start_idx], content[end_idx+1:]

res = extract_body(kernel_path)
if not res:
    print("Could not find start")
    sys.exit(1)

content, start_idx, end_idx, func_body, pre_content, post_content = res

root_if_start = func_body.find('    if (mat.type == 1) {')
if root_if_start == -1: print("Cannot find root if"); sys.exit(1)

# header part ALREADY HAS the open brace of the function block!
header_part = func_body[:root_if_start]

branches = {}

curr_idx = root_if_start
while curr_idx != -1 and curr_idx < len(func_body):
    brace_start = func_body.find('{', curr_idx)
    if brace_start == -1: break
    brace_end = find_matching_brace(func_body, brace_start)
    
    cond_text = func_body[curr_idx:brace_start].strip()
    block_text = func_body[brace_start+1:brace_end]
    
    branches[cond_text] = block_text
    
    next_else = func_body.find('else', brace_end)
    if next_else == -1: break
    
    next_brace_start = func_body.find('{', next_else)
    if next_brace_start == -1: break
    curr_idx = next_else


keys = list(branches.keys())

mirror_opt = next(k for k in keys if "== 1" in k)
glass_opt = next(k for k in keys if "== 2" in k)
thin_opt = next(k for k in keys if "== 5" in k)
metal_opt = next(k for k in keys if "== 3" in k)
plastic_opt = next(k for k in keys if "== 4" in k)
hair_opt = next(k for k in keys if "== 6" in k)
matte_opt = keys[-1] # "else"

def make_func(name, body):
    new_header = header_part.replace('kernel void shade_surface(', f'kernel void {name}(')
    return new_header + body + '\n}\n\n'

new_kernels = ""
new_kernels += make_func("shade_surface_mirror", branches[mirror_opt])
new_kernels += make_func("shade_surface_glass", '\n    if (mat.type == 2) {' + branches[glass_opt] + '\n    } else if (mat.type == 5) {' + branches[thin_opt] + '\n    }')
new_kernels += make_func("shade_surface_metal", branches[metal_opt])
new_kernels += make_func("shade_surface_plastic_coated", branches[plastic_opt])
new_kernels += make_func("shade_surface_hair", branches[hair_opt])
new_kernels += make_func("shade_surface_matte", branches[matte_opt])

new_content = pre_content + new_kernels + post_content

with kernel_path.open('w') as f:
    f.write(new_content)

print("Split completed successfully.")
