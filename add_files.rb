require 'xcodeproj'

project_path = 'jink/jink.xcodeproj'
project = Xcodeproj::Project.open(project_path)
target = project.targets.first

def add_file(group_path, filename, project, target)
  group = project.main_group.find_subpath(group_path, true)
  # check if already exists
  existing = group.files.find { |f| f.path == filename || f.name == filename }
  return if existing

  file_ref = group.new_file(filename)
  target.add_file_references([file_ref])
end

add_file('JinkApp/Models', 'SavedConversation.swift', project, target)
add_file('JinkApp/Features/Passport', 'SavedConversationsView.swift', project, target)
add_file('JinkApp/Features/Passport', 'SavedConversationDetailView.swift', project, target)
add_file('JinkApp/Services', 'GrokContext.swift', project, target)

project.save
puts "Added files to Xcode project successfully."
