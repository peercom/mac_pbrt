import re
import sys

def main():
    path = "Sources/mac_pbrt/Shaders/Kernels.metal"
    with open(path, "r") as f:
        content = f.read()

    # Replacements
    replacements = [
        (r"ray\.lambda\.x\b", "ray.lambda.lambda.x"),
        (r"ray\.lambda\.y\b", "ray.lambda.lambda.y"),
        (r"ray\.lambda\.z\b", "ray.lambda.lambda.z"),
        (r"ray\.lambda\.w\b", "ray.lambda.lambda.w"),
        (r"ray\.lambdaPDF\b", "ray.lambda.pdf"),
        (r"ray\.throughputLambda\.x\b", "ray.throughput.values.x"),
        (r"ray\.throughputLambda\.y\b", "ray.throughput.values.y"),
        (r"ray\.throughputLambda\.z\b", "ray.throughput.values.z"),
        (r"ray\.throughputLambda\.w\b", "ray.throughput.values.w"),
        (r"sample_rgb_illuminant_spectrum_runtime\((\w+),\s*ray\.lambda,\s*rgb2specData\)", r"sample_rgb_illuminant_spectrum_runtime(\1, ray.lambda.lambda, rgb2specData)")
    ]

    for pattern, repl in replacements:
        content = re.sub(pattern, repl, content)

    # Some functions still return float3 for throughput? We might need manual fixes. Let's save and try building.
    with open(path, "w") as f:
        f.write(content)
        
    print("Replacements Complete!")

if __name__ == "__main__":
    main()
