#include <iostream>
#include <pbrt/util/color.h>
#include <pbrt/util/colorspace.h>
#include <pbrt/util/spectrum.h>
using namespace pbrt;
int main(){
    RGBToSpectrumTable::Init(Allocator());
    RGBColorSpace::Init(Allocator());
    RGB samples[] = { RGB(0.09f,0.087f,0.074f), RGB(0.5f,0.2f,0.8f), RGB(1,0,0), RGB(0.1f,0.9f,0.5f) };
    Float lambdas[] = { 450, 550, 650 };
    for (auto rgb: samples) {
        std::cout << "rgb " << rgb[0] << " " << rgb[1] << " " << rgb[2] << "\n";
        RGBIlluminantSpectrum sRGBSpec(*RGBColorSpace::sRGB, rgb);
        RGBIlluminantSpectrum acesSpec(*RGBColorSpace::ACES2065_1, rgb);
        for (Float l: lambdas) std::cout << " l " << l << " srgb " << sRGBSpec(l) << " aces " << acesSpec(l) << "\n";
    }
}
