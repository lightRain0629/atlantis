# This installation's own release notes, one Markdown file per locale in
# docs/personal/changelog/. The changelog page shows them in place of
# upstream's GitHub releases, and the "What's new" popup shows the newest
# entry; without a file both fall back to upstream's releases.
#
# Each entry starts with a "## <day> <month> <year>" heading, newest first.
class Changelog
  DIR = Rails.root.join("docs/personal/changelog")

  def self.source(locale = I18n.locale)
    [ locale, I18n.default_locale ].uniq.map { |l| DIR.join("#{l}.md") }.find(&:file?)&.read
  end

  # The popup's tag for the newest entry, e.g. "v2026.12.20". It comes from
  # the English heading, so every locale marks the same entry as seen, and it
  # has the shape User#mark_release_seen! accepts.
  def self.latest_tag
    heading = latest_section(source(I18n.default_locale))&.first
    "v#{Date.parse(heading).strftime('%Y.%m.%d')}" if heading
  rescue Date::Error
    nil
  end

  # { name:, markdown: } of the newest entry in `locale`, while `tag` is
  # still the newest one.
  def self.latest_entry(tag, locale = I18n.locale)
    return unless tag.present? && tag == latest_tag

    name, markdown = latest_section(source(locale))
    { name: name, markdown: markdown } if name
  end

  def self.latest_section(text)
    section = text.to_s[/^## .*?(?=^## |\z)/m] or return
    heading, body = section.split("\n", 2)
    [ heading.delete_prefix("## ").strip, body.to_s.strip ]
  end
  private_class_method :latest_section
end
