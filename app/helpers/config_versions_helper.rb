module ConfigVersionsHelper
  FIELD_LABELS = {
    "config_yaml" => "deploy.yml", "destination" => "destination", "kamal_hooks" => "hooks",
    "kamal_secrets" => ".kamal/secrets"
  }.freeze

  def config_version_source(version)
    if version.source == "restore" && version.restored_from_number
      t("config_versions.sources.restore", number: version.restored_from_number)
    else
      t("config_versions.sources.#{version.source}")
    end
  end

  # "Edit: deploy.yml, hooks" — where the version came from and which parts it changed.
  def config_version_summary(version)
    fields = Array(version.changed_fields).map do |field|
      FIELD_LABELS[field] || t("config_versions.fields.destination_config_yaml")
    end
    safe_join([ config_version_source(version), (tag.span(fields.join(", "), class: "mono hint") if fields.any?) ].compact, " · ")
  end
end
