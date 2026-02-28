require 'xcodeproj'

project_path = 'mac_pbrt.xcodeproj'
project = Xcodeproj::Project.open(project_path)
target = project.targets.first

def add_file(project, target, file_path, group_path)
  group = project.main_group
  group_path.split('/').each do |component|
    next if component.empty?
    existing = group.children.find { |c| c.display_name == component || c.path == component }
    group = existing || group.new_group(component)
  end
  
  file_ref = group.new_reference(file_path)
  target.add_file_references([file_ref])
  puts "Added #{file_path} to target #{target.name}"
end

add_file(project, target, 'Sources/mac_pbrt/Core/Spectral/RGBSigmoidPolynomial.swift', 'Sources/mac_pbrt/Core/Spectral')
add_file(project, target, 'Sources/mac_pbrt/Core/Spectral/Color.swift', 'Sources/mac_pbrt/Core/Spectral')
add_file(project, target, 'Sources/mac_pbrt/Resources/srgb_spectrum_table.bin', 'Sources/mac_pbrt/Resources')
# Note: Bin files might need to go to resources build phase instead of sources build phase.
# The `add_file_references` puts it in resources if it's not source code.

project.save
puts "Successfully saved project."
