require 'xcodeproj'
project_path = 'mac_pbrt.xcodeproj'
project = Xcodeproj::Project.open(project_path)
target = project.targets.find { |t| t.name == 'mac_pbrt' } || project.targets.first

# Check if the file reference already exists
file_path = 'Sources/mac_pbrt/Core/Shapes/Curve.swift'

# Find existing or create new reference
file_ref = project.files.find { |f| f.path == file_path || f.real_path.to_s.end_with?(file_path) }

unless file_ref
  file_ref = project.main_group.new_file(file_path)
end

# Check if it's already in the target's source build phase
unless target.source_build_phase.files.any? { |f| f.file_ref == file_ref }
  target.add_file_references([file_ref])
  puts "Added #{file_path} to target #{target.name}"
else
  puts "#{file_path} is already in target #{target.name}"
end

project.save
puts "Saved."
