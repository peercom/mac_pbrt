require 'xcodeproj'

repo_root = File.expand_path('../..', __dir__)
project_path = File.join(repo_root, 'mac_pbrt.xcodeproj')
project = Xcodeproj::Project.open(project_path)
target = project.targets.first

def find_group(group, name)
  group.groups.find { |g| g.name == name || g.path == name }
end

sources_group = project.main_group.groups.find { |g| g.display_name == 'Sources' || g.path == 'Sources' } || project.main_group
mac_pbrt_group = find_group(sources_group, 'mac_pbrt') || sources_group
core_group = find_group(mac_pbrt_group, 'Core')

if core_group.nil?
  core_group = mac_pbrt_group
end

file_name = 'Filter.swift'
existing_ref = core_group.files.find { |f| f.path == file_name }
if existing_ref
  puts "#{file_name} already in project."
else
  puts "Adding #{file_name}..."
  file_ref = core_group.new_file(file_name)
  target.source_build_phase.add_file_reference(file_ref)
end

project.save
puts "Project saved successfully."
