class Settings::GuidesController < ApplicationController
  layout "settings"

  def show
    @breadcrumbs = [
      [ t("breadcrumbs.home"), root_path ],
      [ t("breadcrumbs.guides"), nil ]
    ]
    markdown = Redcarpet::Markdown.new(Redcarpet::Render::HTML,
      autolink: true,
      tables: true,
      fenced_code_blocks: true,
      strikethrough: true,
      superscript: true
    )
    guide_source = File.read(Rails.root.join("docs/onboarding/guide.md"))
    # The upstream guide asks readers to report problems to the Sure community and
    # calls the app Sure; show this installation's name and leave that note out.
    guide_source.sub!(/^> \*\*Important:\*\*.*\n(?:>.*\n)*/, "")
    guide_source = Brand::I18nProductName.rebrand(guide_source)
    guide_source.gsub!(/src="assets\/([^"]+)"/) do
      %(src="#{helpers.asset_path(Regexp.last_match(1))}")
    end

    @guide_content = markdown.render(guide_source)
  end
end
