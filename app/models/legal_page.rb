# This installation's public pages (about, privacy policy, terms of service),
# one Markdown file per page and locale in docs/personal/legal/ (e.g.
# privacy.ru.md). /privacy and /terms show them in place of upstream's
# placeholders; /about exists only when its file does.
class LegalPage
  DIR = Rails.root.join("docs/personal/legal")
  PAGES = %w[about privacy terms].freeze

  def self.exists?(page)
    PAGES.include?(page.to_s) && DIR.join("#{page}.#{I18n.default_locale}.md").file?
  end

  def self.source(page, locale = I18n.locale)
    return unless PAGES.include?(page.to_s)

    [ locale, I18n.default_locale ].uniq.map { |l| DIR.join("#{page}.#{l}.md") }.find(&:file?)&.read
  end
end
