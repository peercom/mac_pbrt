require 'xcodeproj'
require 'find'

project_path = 'mac_pbrt.xcodeproj'
project = Xcodeproj::Project.open(project_path)
target = project.targets.first

sources_group = project.main_group.children.find { |c| c.path == 'Sources/mac_pbrt' || c.name == 'mac_pbrt' }
if sources_group.nil?
  puts "Could not find Sources/mac_pbrt group"
  exit 1
end

def find_or_create_group(parent_group, path_components)
  return parent_group if path_components.empty?
  component = path_components.shift
  group = parent_group.children.find { |c| c.class == Xcodeproj::Project::Object::PBXGroup && (c.path == component || c.name == component) }
  if group.nil?
    group = parent_group.new_group(component, component)
  end
  find_or_create_group(group, path_components)
end

added_count = 0
Find.find('Sources/mac_pbrt') do |path|
  next unless path =~ /\.swift$/
  
  rel_path = path.sub(/^Sources\/mac_pbrt\//, '')
  parts = rel_path.split(File::SEPARATOR)
  filename = parts.pop
  
  group = find_or_create_group(sources_group, parts)
  
  file_ref = group.children.find { |c| c.path == filename || c.name == filename }
  if file_ref.nil?
    puts "Adding #{path} to Xcode"
    file_ref = group.new_file(filename)
    target.add_file_references([file_ref])
    added_count += 1
  else
    unless target.source_build_phase.files_references.include?(file_ref)
      puts "Adding #{path} to build phase"
      target.add_file_references([file_ref])
      added_count += 1
    end
  end
end

if added_count > 0
  project.save
  puts "Added #{added_count} files to Xcode project."
else
  puts "All .swift files are already in the Xcode project."
end
