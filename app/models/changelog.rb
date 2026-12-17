# This installation's own release notes, one Markdown file per locale in
# docs/personal/changelog/. The changelog page shows them in place of
# upstream's GitHub releases; without a file it falls back to those.
class Changelog
  DIR = Rails.root.join("docs/personal/changelog")

  def self.source(locale = I18n.locale)
    [ locale, I18n.default_locale ].uniq.map { |l| DIR.join("#{l}.md") }.find(&:file?)&.read
  end
end
