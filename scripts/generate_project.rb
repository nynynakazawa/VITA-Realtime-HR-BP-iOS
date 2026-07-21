#!/usr/bin/env ruby
# Generates VITA.xcodeproj (app target + unit-test target) from the source tree.
# Re-runnable: regenerates the project referencing every .swift under VITA/ and VITATests/.
require 'xcodeproj'
require 'fileutils'
require_relative 'signing_config'

root = File.expand_path(File.join(__dir__, '..'))
proj_path = File.join(root, 'VITA.xcodeproj')

# Fresh project each run (source of truth is the file tree).
FileUtils.rm_rf(proj_path)
project = Xcodeproj::Project.new(proj_path)

DEPLOYMENT_TARGET = '17.0'
SWIFT_VERSION = '5.0'

app = project.new_target(:application, 'VITA', :ios, DEPLOYMENT_TARGET)
test = project.new_target(:unit_test_bundle, 'VITATests', :ios, DEPLOYMENT_TARGET)

# ---- Helper: recursively mirror a directory into a PBXGroup and attach sources ----
RESOURCE_EXTS = %w[.mid .json .plist].freeze

def add_tree(project, group, dir, target, info_plist_abs)
  Dir.children(dir).sort.each do |name|
    path = File.join(dir, name)
    if File.directory?(path)
      if File.extname(name) == '.xcassets'
        ref = group.new_reference(path)
        ref.last_known_file_type = 'folder.assetcatalog'
        target.resources_build_phase.add_file_reference(ref)
        next
      end

      subgroup = group.new_group(name, path)
      add_tree(project, subgroup, path, target, info_plist_abs)
    else
      next if name == '.DS_Store'
      ref = group.new_reference(path)
      ext = File.extname(name)
      if ext == '.swift'
        target.source_build_phase.add_file_reference(ref)
      elsif path == info_plist_abs
        # Info.plist is referenced via INFOPLIST_FILE, not a build phase.
      elsif RESOURCE_EXTS.include?(ext)
        target.resources_build_phase.add_file_reference(ref)
      end
    end
  end
end

app_group = project.main_group.new_group('VITA', File.join(root, 'VITA'))
info_plist_abs = File.join(root, 'VITA', 'App', 'Info.plist')
add_tree(project, app_group, File.join(root, 'VITA'), app, info_plist_abs)

test_group = project.main_group.new_group('VITATests', File.join(root, 'VITATests'))
add_tree(project, test_group, File.join(root, 'VITATests'), test, nil)

test.add_dependency(app)

# ---- Build settings ----
app.build_configurations.each do |config|
  bs = config.build_settings
  bs['PRODUCT_BUNDLE_IDENTIFIER'] = 'com.nakazawa.vita'
  bs['PRODUCT_NAME'] = '$(TARGET_NAME)'
  bs['SWIFT_VERSION'] = SWIFT_VERSION
  bs['IPHONEOS_DEPLOYMENT_TARGET'] = DEPLOYMENT_TARGET
  bs['TARGETED_DEVICE_FAMILY'] = '1,2'
  bs['INFOPLIST_FILE'] = 'VITA/App/Info.plist'
  bs['GENERATE_INFOPLIST_FILE'] = 'NO'
  bs['DEVELOPMENT_TEAM'] = VitaSigning::TEAM_ID
  bs['CODE_SIGN_STYLE'] = 'Automatic'
  bs['MARKETING_VERSION'] = '1.0'
  bs['CURRENT_PROJECT_VERSION'] = '1'
  bs['ENABLE_TESTABILITY'] = 'YES'
  bs['CODE_SIGNING_REQUIRED'] = 'YES'
  bs['CODE_SIGNING_ALLOWED'] = 'YES'
  bs['CODE_SIGN_IDENTITY'] = VitaSigning::DEVELOPMENT_CERTIFICATE
  bs['SWIFT_EMIT_LOC_STRINGS'] = 'YES'
  bs['ASSETCATALOG_COMPILER_APPICON_NAME'] = 'AppIcon'
end

test.build_configurations.each do |config|
  bs = config.build_settings
  bs['PRODUCT_BUNDLE_IDENTIFIER'] = 'com.nakazawa.vitaTests'
  bs['PRODUCT_NAME'] = '$(TARGET_NAME)'
  bs['SWIFT_VERSION'] = SWIFT_VERSION
  bs['IPHONEOS_DEPLOYMENT_TARGET'] = DEPLOYMENT_TARGET
  bs['GENERATE_INFOPLIST_FILE'] = 'YES'
  bs['TEST_HOST'] = '$(BUILT_PRODUCTS_DIR)/VITA.app/VITA'
  bs['BUNDLE_LOADER'] = '$(TEST_HOST)'
  bs['DEVELOPMENT_TEAM'] = VitaSigning::TEAM_ID
  bs['CODE_SIGN_STYLE'] = 'Automatic'
  bs['CODE_SIGNING_REQUIRED'] = 'NO'
  bs['CODE_SIGNING_ALLOWED'] = 'NO'
  bs['CODE_SIGN_IDENTITY'] = VitaSigning::DEVELOPMENT_CERTIFICATE
end

# Shared scheme so `xcodebuild -scheme VITA` works and runs the tests.
project.save
scheme = Xcodeproj::XCScheme.new
scheme.add_build_target(app)
scheme.add_test_target(test)
scheme.set_launch_target(app)
scheme.save_as(proj_path, 'VITA', true)

puts "Generated #{proj_path}"
