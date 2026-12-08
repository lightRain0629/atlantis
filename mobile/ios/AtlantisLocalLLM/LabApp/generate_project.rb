# Generates LLMLab.xcodeproj, the on-device test bench for AtlantisLocalLLM.
#   GEM_HOME=/opt/homebrew/Cellar/cocoapods/1.17.0_1/libexec /opt/homebrew/opt/ruby/bin/ruby generate_project.rb
require "xcodeproj"

dir = __dir__
path = File.join(dir, "LLMLab.xcodeproj")
project = Xcodeproj::Project.new(path)
target = project.new_target(:application, "LLMLab", :ios, "17.0")

group = project.main_group.new_group("LLMLab", "LLMLab")
sources = %w[LLMLabApp.swift LabRunner.swift LabIntent.swift].map { |f| group.new_reference(f) }
target.add_file_references(sources)
group.new_reference("Info.plist")
group.new_reference("LLMLab.entitlements")

cases = project.main_group.new_reference("../Eval/cases.json")
target.resources_build_phase.add_file_reference(cases)

package = project.new(Xcodeproj::Project::Object::XCLocalSwiftPackageReference)
package.relative_path = ".."
project.root_object.package_references << package
dependency = project.new(Xcodeproj::Project::Object::XCSwiftPackageProductDependency)
dependency.product_name = "AtlantisLocalLLM"
dependency.package = package
target.package_product_dependencies << dependency
target.frameworks_build_phase.add_file_reference(nil).tap { |f| f.product_ref = dependency }

target.build_configurations.each do |config|
  s = config.build_settings
  s["PRODUCT_BUNDLE_IDENTIFIER"] = "dev.umyt.atlantis.llmlab"
  s["PRODUCT_NAME"] = "LLM Lab"
  s["DEVELOPMENT_TEAM"] = "RYNL54USUS"
  s["CODE_SIGN_STYLE"] = "Automatic"
  s["CODE_SIGN_ENTITLEMENTS"] = "LLMLab/LLMLab.entitlements"
  s["GENERATE_INFOPLIST_FILE"] = "YES"
  s["INFOPLIST_FILE"] = "LLMLab/Info.plist"
  s["INFOPLIST_KEY_UILaunchScreen_Generation"] = "YES"
  s["INFOPLIST_KEY_CFBundleDisplayName"] = "LLM Lab"
  s["MARKETING_VERSION"] = "0.1"
  s["CURRENT_PROJECT_VERSION"] = "1"
  s["SWIFT_VERSION"] = "5.0"
  s["TARGETED_DEVICE_FAMILY"] = "1"
  s["IPHONEOS_DEPLOYMENT_TARGET"] = "17.0"
  s["ENABLE_DEBUG_DYLIB"] = "NO"
end

project.save
puts "wrote #{path}"
