require 'xcodeproj'

project_path = 'mac_pbrt.xcodeproj'
project = Xcodeproj::Project.open(project_path)
target = project.targets.first

# Remove bad reference
target.source_build_phase.files_references.each do |f|
    if f.path == 'LayeredBxDF.swift'
        f.remove_from_project
    end
end

group = project.main_group.find_subpath(File.join('Sources', 'mac_pbrt', 'Core'), true)
file = group.new_file('Sources/mac_pbrt/Core/LayeredBxDF.swift')
target.add_file_references([file])
project.save
