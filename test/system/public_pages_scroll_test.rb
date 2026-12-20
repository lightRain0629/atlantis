require "application_system_test_case"

class PublicPagesScrollTest < ApplicationSystemTestCase
  test "a long public page scrolls down to its footer" do
    page.current_window.resize_to(800, 600)

    %w[/privacy /terms /about].each do |path|
      visit path
      assert_selector "footer", visible: :all
      assert_not footer_in_view?, "#{path}: the footer starts below the fold"

      # The page area gets its height from a script on load; scroll until it has.
      wait_until do
        page.execute_script("document.querySelector('footer').closest('.overflow-y-auto')?.scrollTo(0, 1e6)")
        footer_in_view?
      end
      assert footer_in_view?, "#{path}: scrolling reaches the footer"
    end
  end

  private
    def footer_in_view?
      page.evaluate_script("(() => { const r = document.querySelector('footer').getBoundingClientRect(); return r.top < window.innerHeight && r.bottom > 0; })()")
    end
end
