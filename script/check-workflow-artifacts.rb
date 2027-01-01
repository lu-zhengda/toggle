# Run from the repository root. Release and Pages handoffs must succeed.
require "date"
require "yaml"

uploads = %w[actions/upload-artifact actions/upload-artifact/merge actions/upload-pages-artifact]

release = ".github/workflows/release-publish.yml"
bundle = 'toggle-${{ inputs.tag }}'
handoff = { "build" => "actions/upload-artifact", "publish" => "actions/download-artifact" }
errors = []

paths = Dir.glob(".github/workflows/*.{yml,yaml}") +
        Dir.glob(".github/actions/**/action.{yml,yaml}")
paths.each do |path|
  document = YAML.safe_load(File.read(path), aliases: true, permitted_classes: [Date, Time])
  if path.start_with?(".github/actions/")
    runs = document.fetch("runs")
    next unless runs["using"] == "composite"

    groups = { "composite" => runs }
  else
    groups = document.fetch("jobs")
  end

  groups.each do |job, config|
    Array(config["steps"]).each_with_index do |step, index|
      action = step["uses"].to_s.downcase.split("@").first
      next unless uploads.include?(action) || action == "actions/download-artifact"

      location = "#{path} #{job} step #{index + 1}"
      inputs = (step["with"] || {}).transform_keys { |key| key.to_s.downcase }
      if path == release && inputs["name"] == bundle &&
         action == handoff[job]
        handoff.delete(job)
        unless [config, step].all? { |item| item.fetch("continue-on-error", false) == false }
          errors << "#{location} must fail on release handoff errors"
        end
        if job == "build" && inputs["retention-days"].to_s != "1"
          errors << "#{location} must retain the release bundle for one day"
        end
      elsif path == ".github/workflows/pages.yml" && job == "build" &&
            action == "actions/upload-pages-artifact"
        unless inputs["path"] == "site/public" && inputs["retention-days"].to_s == "1" &&
               [config, step].all? { |item| item.fetch("continue-on-error", false) == false }
          errors << "#{location} must upload site/public for one day and fail on Pages errors"
        end
      elsif uploads.include?(action)
        unless step["continue-on-error"] == true
          errors << "#{location} needs continue-on-error: true"
        end
        unless inputs["retention-days"].to_s.match?(/\A[1-7]\z/)
          errors << "#{location} needs retention-days between 1 and 7"
        end
      end
    end
  end
end

handoff.each { |job, operation| errors << "#{release} missing #{bundle} #{operation} in #{job}" }
abort errors.join("\n") unless errors.empty?
