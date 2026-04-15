require 'xcodeproj'

project_path = 'jink/jink.xcodeproj'
project = Xcodeproj::Project.open(project_path)

target = project.targets.find { |t| t.name == 'jink' }

# Find the group
group = project.main_group.find_subpath(File.join('JinkApp', 'DesignSystem'), true)
group.set_source_tree('<group>')

# Add the file reference
file_path = 'jink/JinkApp/DesignSystem/TerminalHeader.swift'
file_ref = group.new_file('TerminalHeader.swift')

# Add it to the target's source build phase if not already there
source_build_phase = target.source_build_phase
unless source_build_phase.files_references.include?(file_ref)
  source_build_phase.add_file_reference(file_ref)
end

project.save
puts "Successfully added TerminalHeader.swift to xcodeproj"