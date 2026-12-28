# Run from the repository root. Only the signed release crosses a job boundary.
require "yaml"

release = "release-publish.yml"
bundle = 'toggle-${{ inputs.tag }}'
handoff = { "build" => "actions/upload-artifact", "publish" => "actions/download-artifact" }
errors = []

Dir.glob(".github/workflows/*.{yml,yaml}", File::FNM_DOTMATCH).each do |path|
  workflow = YAML.safe_load(File.read(path), aliases: true)
  workflow.fetch("jobs").each do |job, config|
    Array(config["steps"]).each_with_index do |step, index|
      action = step["uses"].to_s.downcase.split("@").first
      next unless %w[actions/upload-artifact actions/download-artifact].include?(action)

      location = "#{path} job #{job} step #{index + 1}"
      inputs = (step["with"] || {}).transform_keys(&:downcase)
      if File.basename(path) == release && inputs["name"] == bundle &&
         action == handoff[job]
        handoff.delete(job)
        unless [config, step].all? { |item| item.fetch("continue-on-error", false) == false }
          errors << "#{location} must fail on release handoff errors"
        end
        if job == "build" && inputs["retention-days"].to_s != "1"
          errors << "#{location} must retain the release bundle for one day"
        end
      elsif action == "actions/upload-artifact"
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
