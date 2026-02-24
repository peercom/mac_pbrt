require 'xcodeproj'

project_path = 'mac_pbrt.xcodeproj'
project = Xcodeproj::Project.open(project_path)

# Find the main target
target = project.targets.first

# Find the group Sources/mac_pbrt/Core
main_group = project.main_group
sources_group = main_group.find_subpath('Sources/mac_pbrt/Core', false)

unless sources_group
  sources_group = project.main_group.find_subpath('mac_pbrt/Sources/mac_pbrt/Core', false)
end

unless sources_group
  puts "Could not find Core group!"
  exit(1)
end

['HaltonSampler.swift', 'Primes.swift'].each do |file_name|
  file_path = "Sources/mac_pbrt/Core/#{file_name}"
  
  # Check if already exists
  existing = sources_group.files.find { |f| f.path == file_name || f.path == file_path }
  if existing
    puts "#{file_name} is already in the project."
  else
    puts "Adding #{file_name}..."
    file_ref = sources_group.new_file(file_name)
    target.source_build_phase.add_file_reference(file_ref)
  end
end

project.save
puts "Project saved."
