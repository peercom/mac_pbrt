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
  
  # Check if reference already exists
  file_ref = group.children.find { |c| c.path == File.basename(file_path) }
  unless file_ref
      file_ref = group.new_reference(file_path)
  end
  
  # For python script, add to resources
  if file_path.end_with?('.py')
    resources_build_phase = target.resources_build_phase
    unless resources_build_phase.files_references.include?(file_ref)
      resources_build_phase.add_file_reference(file_ref)
      puts "Added #{file_path} to Copy Bundle Resources"
    end
  else
    source_build_phase = target.source_build_phase
    unless source_build_phase.files_references.include?(file_ref)
        source_build_phase.add_file_reference(file_ref)
        puts "Added #{file_path} to target #{target.name} Sources"
    end
  end
end

add_file(project, target, 'Sources/mac_pbrt/Core/Import/BlenderImporter.swift', 'Sources/mac_pbrt/Core/Import')
add_file(project, target, 'Sources/mac_pbrt/Resources/mac_pbrt_export.py', 'Sources/mac_pbrt/Resources')

project.save
puts "Successfully saved project."
