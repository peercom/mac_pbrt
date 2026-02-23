#include <metal_stdlib>
#include <metal_raytracing>

using namespace metal;
using namespace raytracing;

kernel void test_user_instance_id() {
    intersector<triangle_data, instancing> inter;
    typename intersector<triangle_data, instancing>::result_type result;
    uint instance = result.get_user_instance_id();
}
