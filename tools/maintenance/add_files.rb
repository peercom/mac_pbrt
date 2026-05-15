require 'xcodeproj'

repo_root = File.expand_path('../..', __dir__)
project_path = File.join(repo_root, 'mac_pbrt.xcodeproj')
project = Xcodeproj::Project.open(project_path)
target = project.targets.first

# Traverse main group to find the exact group containing 'Core'
def find_group(group, name)
  group.groups.find { |g| g.name == name || g.path == name }
end

sources_group = project.main_group.groups.find { |g| g.display_name == 'Sources' || g.path == 'Sources' } || project.main_group
mac_pbrt_group = find_group(sources_group, 'mac_pbrt') || sources_group
core_group = find_group(mac_pbrt_group, 'Core')

if core_group.nil?
  puts "Core group not found directly. Let's create it or use mac_pbrt_group."
  core_group = mac_pbrt_group
end

files_to_add = ['Primes.swift', 'HaltonSampler.swift']

files_to_add.each do |file_name|
  # We check if the file already exists in the group
  existing_ref = core_group.files.find { |f| f.path == file_name }
  if existing_ref
    puts "#{file_name} already in project."
  else
    puts "Adding #{file_name}..."
    file_ref = core_group.new_file(file_name)
    target.source_build_phase.add_file_reference(file_ref)
  end
end

project.save
puts "Project saved successfully."
