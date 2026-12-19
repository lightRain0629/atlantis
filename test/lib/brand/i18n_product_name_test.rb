require "test_helper"

class Brand::I18nProductNameTest < ActiveSupport::TestCase
  Subject = Brand::I18nProductName

  test "the default name leaves translations untouched" do
    data = { title: "Welcome to Sure" }

    assert_same data, Subject.rebrand(data, name: "Sure")
  end

  test "replaces the whole capitalised word only" do
    assert_equal "Atlantis reads the PDF", Subject.rebrand("Sure reads the PDF", name: "Atlantis")
    assert_equal "Name in Atlantis's ledger", Subject.rebrand("Name in Sure's ledger", name: "Atlantis")
    assert_equal "Книга Atlantis", Subject.rebrand("Книга Sure", name: "Atlantis")

    assert_equal "Make sure Atlantis-hosted data", Subject.rebrand("Make sure Sure-hosted data", name: "Atlantis")

    [ "Are you sure?", "make sure", "ensure", "Assure", "SureFinance", "SURE" ].each do |text|
      assert_equal text, Subject.rebrand(text, name: "Atlantis")
    end
  end

  test "turns the article a into an before a name that starts with a vowel" do
    assert_equal "Linked to an Atlantis account", Subject.rebrand("Linked to a Sure account", name: "Atlantis")
    assert_equal "An Atlantis account", Subject.rebrand("A Sure account", name: "Atlantis")
    assert_equal "Linked to a Moneybox account", Subject.rebrand("Linked to a Sure account", name: "Moneybox")
    assert_equal "Open the Atlantis app", Subject.rebrand("Open the Sure app", name: "Atlantis")
  end

  test "keeps placeholders and HTML markup intact" do
    text = %(%{Sure} and %<Sure>s in <a href="/Sure" title="Sure">Sure</a>, run by %{product_name})

    assert_equal %(%{Sure} and %<Sure>s in <a href="/Sure" title="Sure">Atlantis</a>, run by %{product_name}),
      Subject.rebrand(text, name: "Atlantis")
  end

  test "walks hashes and arrays and leaves other values alone" do
    callable = ->(*) { "Sure" }
    data = {
      "one" => "Open Sure",
      list: [ "Sure", "no word", { nested: "Sure ledger" } ],
      count: 3,
      link: :"other.key",
      proc: callable
    }

    result = Subject.rebrand(data, name: "Atlantis")

    assert_equal "Open Atlantis", result["one"]
    assert_equal [ "Atlantis", "no word", { nested: "Atlantis ledger" } ], result[:list]
    assert_equal 3, result[:count]
    assert_equal :"other.key", result[:link]
    assert_same callable, result[:proc]
  end

  test "keeps frozen strings frozen" do
    assert_predicate Subject.rebrand("Open Sure".freeze, name: "Atlantis"), :frozen?
  end

  test "skips excluded keys and everything under them" do
    data = {
      onboardings: { trial: { title: "Try Sure" }, other: "Sure" },
      subscriptions: { create: { welcome: "Welcome to Sure!" } },
      subscriptions_extra: "Sure",
      imports: { new: { import_sure: "Import from Sure" } }
    }

    result = Subject.rebrand(data, name: "Atlantis")

    assert_equal "Try Sure", result[:onboardings][:trial][:title]
    assert_equal "Atlantis", result[:onboardings][:other]
    assert_equal "Welcome to Sure!", result[:subscriptions][:create][:welcome]
    assert_equal "Atlantis", result[:subscriptions_extra]
    assert_equal "Import from Atlantis", result[:imports][:new][:import_sure]
  end

  test "the I18n backend stores rebranded translations and interpolates afterwards" do
    Subject.stubs(:product_name).returns("Atlantis")
    backend = I18n::Backend::Simple.new
    backend.store_translations(:en, greeting: { html: "<b>Sure</b> says hi to %{name}" })

    assert_equal "<b>Atlantis</b> says hi to Sure Bank", backend.translate(:en, "greeting.html", name: "Sure Bank")
  end

  test "the I18n backend changes nothing under the default name" do
    Subject.stubs(:product_name).returns("Sure")
    backend = I18n::Backend::Simple.new
    backend.store_translations(:en, title: "Sure")

    assert_equal "Sure", backend.translate(:en, "title")
  end

  test "only excluded keys still say Sure in the real en and ru translations" do
    Subject.stubs(:product_name).returns("Atlantis")
    backend = I18n::Backend::Simple.new
    files = Dir[Rails.root.join("config/locales/**/*.yml")].grep(/(\A|[.\/])(en|ru)\.yml\z/)
    backend.load_translations(*files)

    %i[en ru].each do |locale|
      leftovers = leaves(backend.translations[locale]).select { |_path, value| value.match?(/(?<![\p{L}\p{N}_])Sure(?![\p{L}\p{N}_])/) }
      unexpected = leftovers.reject { |path, _value| Subject.excluded?(path) }

      assert_empty unexpected.map(&:first), "#{locale} keys still saying Sure outside the exclusions"
    end

    assert_equal "Atlantis", backend.translate(:en, "sessions.new.title")
    assert_equal "Книга Atlantis", backend.translate(:ru, "account_statements.show.ledger_amount")
    assert_equal "Try Sure for 45 days", backend.translate(:en, "onboardings.trial.title")
    assert_equal "Import from Atlantis", backend.translate(:en, "imports.new.import_sure")
  end

  private
    def leaves(node, path = nil, out = [])
      case node
      when Hash then node.each { |key, value| leaves(value, [ path, key ].compact.join("."), out) }
      when Array then node.each { |value| leaves(value, path, out) }
      when String then out << [ path, node ]
      end
      out
    end
end
