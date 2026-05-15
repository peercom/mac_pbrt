import sys
from pathlib import Path

repo_root = Path(__file__).resolve().parents[2]
file_path = repo_root / 'Sources/mac_pbrt/Shaders/Kernels.metal'
with file_path.open('r') as f:
    content = f.read()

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

start_idx = content.find('kernel void shade_surface(')
if start_idx == -1: sys.exit(1)

b_start = content.find('{', start_idx)
b_end = find_matching_brace(content, b_start)
func_body = content[b_start+1:b_end] # Exclude outmost braces
func_header = content[start_idx:b_start]

pre_content = content[:start_idx]
post_content = content[b_end+1:]

# Split func_body into Header part
root_if_start = func_body.find('    if (mat.type == 1) {')
header_part = func_body[:root_if_start]

def get_block_interior(cond_str):
    idx = func_body.find(cond_str)
    if idx == -1: return ''
    b_start = func_body.find('{', idx)
    b_end = find_matching_brace(func_body, b_start)
    return func_body[b_start+1:b_end]

mirror_body = get_block_interior('    if (mat.type == 1) {')
glass_body  = get_block_interior('    } else if (mat.type == 2) {')
thin_body   = get_block_interior('    } else if (mat.type == 5) {')
metal_body  = get_block_interior('    } else if (mat.type == 3) {')
plast_body  = get_block_interior('    } else if (mat.type == 4 || mat.type == 7) {')
hair_body   = get_block_interior('    } else if (mat.type == 6) {')

matte_start_idx = func_body.find('    } else {')
m_b_start = func_body.find('{', matte_start_idx)
m_b_end = find_matching_brace(func_body, m_b_start)
matte_body = func_body[m_b_start+1:m_b_end]

# Fallthrough is everything after matte block closes!
fallthrough_body = func_body[m_b_end+1:]

def make_kernel(name, logic, add_fallthrough=False):
    head = func_header.replace('shade_surface', name)
    body = header_part + '\n' + logic
    if add_fallthrough:
        body += '\n' + fallthrough_body
    return head.rstrip() + ' {\n' + body.strip() + '\n}\n\n'

new_k = ''
new_k += make_kernel('shade_surface_mirror', mirror_body, add_fallthrough=True)
new_k += make_kernel('shade_surface_glass', '\n    if (mat.type == 2) {\n        ' + glass_body.strip() + '\n    } else if (mat.type == 5) {\n        ' + thin_body.strip() + '\n    }\n', add_fallthrough=False)
new_k += make_kernel('shade_surface_metal', metal_body, add_fallthrough=True)
new_k += make_kernel('shade_surface_plastic_coated', plast_body, add_fallthrough=True)
new_k += make_kernel('shade_surface_hair', hair_body, add_fallthrough=True)
new_k += make_kernel('shade_surface_matte', matte_body, add_fallthrough=True)

with file_path.open('w') as f:
    f.write(pre_content + new_k + post_content)
print('Done!')
