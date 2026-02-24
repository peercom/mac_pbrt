require 'xcodeproj'

project_path = 'mac_pbrt.xcodeproj'
project = Xcodeproj::Project.open(project_path)
target = project.targets.first

group = project.main_group.find_subpath(File.join('Sources', 'mac_pbrt', 'Core'), true)
file = group.new_file('LayeredBxDF.swift')
target.add_file_references([file])
project.save
