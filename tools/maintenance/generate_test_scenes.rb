require 'fileutils'

FileUtils.mkdir_p('test_scenes')

materials = [
  ['diffuse', '"rgb reflectance" [0.8 0.2 0.2]'],
  ['matte', '"rgb Kd" [0.2 0.8 0.2]'],
  ['coateddiffuse', '"rgb reflectance" [0.8 0.8 0.2] "float roughness" [0.1]'],
  ['plastic', '"rgb Kd" [0.2 0.2 0.8] "float roughness" [0.1]'],
  ['dielectric', '"float eta" [1.5]'],
  ['glass', '"float eta" [1.5]'],
  ['conductor', '"rgb eta" [0.2 0.2 0.2] "rgb k" [3.0 3.0 3.0]'],
  ['metal', '"rgb eta" [0.2 0.2 0.2] "rgb k" [3.0 3.0 3.0]'],
  ['coatedconductor', '"float conductor.roughness" [0.1]'],
  ['mirror', ''],
  ['subsurface', '"rgb reflectance" [0.8 0.4 0.4] "float sigma" [2.0]'],
  ['mix', '"string materials" ["m1" "m2"] "float amount" [0.5]']
]

base_scene = <<~PBRT
LookAt 0 2 5  0 0 0  0 1 0
Camera "perspective" "float fov" [45]
Sampler "halton" "integer pixelsamples" [64]
Integrator "volpath" "integer maxdepth" [5]
Film "rgb" "string filename" ["%s.exr"] "integer xresolution" [400] "integer yresolution" [400]

WorldBegin
  LightSource "infinite" "rgb L" [1 1 1]
  
  AttributeBegin
    Translate 0 -1 0
    Material "diffuse" "rgb reflectance" [0.5 0.5 0.5]
    Shape "disk" "float radius" [10]
  AttributeEnd

  AttributeBegin
    Translate 0 1 0
%s
    Shape "sphere" "float radius" [1]
  AttributeEnd
WorldEnd
PBRT

materials.each do |mat, params|
  filename = "test_scenes/mat_#{mat}.pbrt"
  
  mat_def = ""
  if mat == 'mix'
    mat_def += "    MakeNamedMaterial \"m1\" \"string type\" [ \"diffuse\" ] \"rgb reflectance\" [ 1 0 0 ]\\n"
    mat_def += "    MakeNamedMaterial \"m2\" \"string type\" [ \"mirror\" ]\\n"
  end
  mat_def += "    Material \"#{mat}\" #{params}"
  
  File.write(filename, sprintf(base_scene, "mat_#{mat}", mat_def))
end

lights = [
  ['point', 'LightSource "point" "rgb I" [50 50 50] "point3 from" [2 4 2]'],
  ['distant', 'LightSource "distant" "rgb L" [3 3 3] "point3 from" [1 1 1] "point3 to" [0 0 0]'],
  ['infinite', 'LightSource "infinite" "rgb L" [1 1 1]'],
  ['area', "AttributeBegin\\n      Translate 0 4 0\\n      AreaLightSource \"diffuse\" \"rgb L\" [20 20 20]\\n      Shape \"sphere\" \"float radius\" [0.5]\\n    AttributeEnd"]
]

light_base_scene = <<~PBRT
LookAt 0 2 5  0 0 0  0 1 0
Camera "perspective" "float fov" [45]
Sampler "halton" "integer pixelsamples" [64]
Integrator "volpath" "integer maxdepth" [5]
Film "rgb" "string filename" ["%s.exr"] "integer xresolution" [400] "integer yresolution" [400]

WorldBegin
  %s
  
  AttributeBegin
    Translate 0 -1 0
    Material "diffuse" "rgb reflectance" [0.5 0.5 0.5]
    Shape "disk" "float radius" [10]
  AttributeEnd

  AttributeBegin
    Translate 0 1 0
    Material "diffuse" "rgb reflectance" [0.8 0.8 0.8]
    Shape "sphere" "float radius" [1]
  AttributeEnd
WorldEnd
PBRT

lights.each do |light, defn|
  filename = "test_scenes/light_#{light}.pbrt"
  File.write(filename, sprintf(light_base_scene, "light_#{light}", defn))
end
