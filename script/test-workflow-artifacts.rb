require "fileutils"
require "open3"
require "tmpdir"
require "yaml"

def check(expected_error = nil)
  checker = File.join(__dir__, "check-workflow-artifacts.rb")
  output, status = Open3.capture2e(RbConfig.ruby, checker)
  if expected_error
    return if !status.success? && output.include?(expected_error)
  elsif status.success?
    return
  end

  abort "Expected #{expected_error || 'success'}, got #{status.exitstatus}: #{output}"
end

def upload(action, days: 3, tolerate: true)
  step = { "uses" => "#{action}@#{'a' * 40}", "with" => { "path" => "dist" } }
  step["with"]["retention-days"] = days unless days.nil?
  step["continue-on-error"] = tolerate unless tolerate.nil?
  step
end

Dir.mktmpdir do |dir|
  release = ".github/workflows/release-publish.yml"
  original = File.read(release)
  Dir.chdir(dir) do
    FileUtils.mkdir_p(".github/workflows")
    File.write(release, original)
    check

    workflow = ".github/workflows/preview.yaml"
    write_step = lambda do |step|
      File.write(workflow, { "jobs" => { "preview" => { "steps" => [step] } } }.to_yaml)
    end
    %w[actions/upload-artifact actions/upload-pages-artifact actions/upload-artifact/merge].each do |action|
      write_step.call(upload(action, days: "7"))
      check
      [nil, 0, 8].each do |days|
        write_step.call(upload(action, days: days))
        check("needs retention-days")
      end
      [nil, false].each do |flag|
        write_step.call(upload(action, tolerate: flag))
        check("needs continue-on-error")
      end
    end
    File.delete(workflow)

    pages = ".github/workflows/pages.yml"
    step = upload("actions/upload-pages-artifact", days: 1, tolerate: false)
    step["with"]["path"] = "site/public"
    config = { "jobs" => { "build" => { "steps" => [step] } } }
    File.write(pages, config.to_yaml)
    check
    step["continue-on-error"] = true
    File.write(pages, config.to_yaml)
    check("fail on Pages errors")
    File.delete(pages)

    FileUtils.mkdir_p(".github/actions/nested/preview")
    %w[yml yaml].each do |extension|
      path = ".github/actions/nested/preview/action.#{extension}"
      File.write(path, <<~YAML)
        runs:
          using: composite
          steps:
            - uses: actions/upload-artifact@#{'a' * 40}
              continue-on-error: true
              with:
                on: 2026-01-01
                timestamp: 2026-01-01T00:00:00Z
                retention-days: 9
      YAML
      check("needs retention-days")
      File.write(path, File.read(path).sub("retention-days: 9", "retention-days: 3"))
      check
    end

    %w[upload download].each do |operation|
      action = "actions/#{operation}-artifact"
      File.write(release, original.sub("- uses: #{action}", "- continue-on-error: true\n        uses: #{action}"))
      check("must fail on release handoff errors")
    end
    %w[build publish].each do |job|
      File.write(release, original.sub("  #{job}:\n", "  #{job}:\n    continue-on-error: true\n"))
      check("must fail on release handoff errors")
    end
    File.write(release, original.sub("retention-days: 1", "retention-days: 14"))
    check("one day")
    File.write(release, original.sub("actions/download-artifact", "actions/checkout"))
    check("missing")
  end
end
puts "Artifact policy tests passed."
