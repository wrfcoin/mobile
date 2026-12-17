# Load the release helpers without defining or executing any Fastlane lanes.
def default_platform(*) end
def desc(*) end
def lane(*) end
def platform(*) end
module UI
  def self.user_error!(message)
    raise ArgumentError, message
  end
end
load File.expand_path("../fastlane/Fastfile", __dir__)

Dir.chdir(File.expand_path("..", __dir__))
%w[RELEASE_VERSION RELEASE_NOTES_PATH BUILD_NUMBER].each { |key| ENV.delete(key) }
context = validated_release_context
summary = release_notes_summary(context.fetch(:version))
raise "empty store copy" if summary.empty?
raise "Markdown heading or bullet in store copy" if summary.match?(/(?:^|\s)(?:#+|[-*])\s/)
raise "summary changed section" if summary.include?("Unreleased")

require "tempfile"
Tempfile.create("release-notes") do |file|
  ENV["RELEASE_NOTES_PATH"] = file.path
  file.write("## [9.1.0]\n\n- First change\n### Added\n- Second change\n\n## [9.0.0]\n- Older item\n")
  file.flush
  raise "lost or mixed notes" unless release_notes_summary("9.1.0") == "First change Second change"
  file.rewind
  file.truncate(0)
  file.write("## 9.1.0 - 2026-01-02\r\n### Fixed\r\n* One fix\r\n## [9.1.1]\r\n")
  file.flush
  raise "dated summary" unless release_notes_summary("9.1.0") == "One fix"
  begin
    release_notes("9.1.1")
    raise "accepted empty release"
  rescue ArgumentError => error
    raise unless error.message.include?("empty")
  end
  begin
    release_notes("8.0.0")
    raise "accepted missing release"
  rescue ArgumentError => error
    raise unless error.message.include?("does not contain")
  end
end
puts "Release context and plain-language summary passed"
