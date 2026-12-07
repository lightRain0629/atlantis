# frozen_string_literal: true

# The family's AI usage (Ai::UsageSummary): today's free allowance on the
# instance's key and the family's own key's tokens. Any family member may read
# it. Contract: docs/personal/ai-keys-and-usage.md
class Api::V1::AiUsagesController < Api::V1::BaseController
  before_action :ensure_read_scope

  def show
    render_json(Ai::UsageSummary.new(current_resource_owner.family).to_h)
  end
end
