# This installation's privacy policy and terms of service, one Markdown file
# per page and locale in docs/personal/legal/ (e.g. privacy.ru.md). The
# /privacy and /terms pages show them in place of upstream's placeholders.
class LegalPage
  DIR = Rails.root.join("docs/personal/legal")
  PAGES = %w[privacy terms].freeze

  def self.exists?(page)
    PAGES.include?(page.to_s) && DIR.join("#{page}.#{I18n.default_locale}.md").file?
  end

  def self.source(page, locale = I18n.locale)
    return unless PAGES.include?(page.to_s)

    [ locale, I18n.default_locale ].uniq.map { |l| DIR.join("#{page}.#{l}.md") }.find(&:file?)&.read
  end
end
