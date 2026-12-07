# The family's own AI key (FamilyAiKey): family admins add, replace and remove
# it, and choose the features it serves. The key itself is never shown again
# after saving, only its last 4 characters.
class Settings::AiKeysController < ApplicationController
  layout "settings"

  before_action :require_admin!
  before_action :set_breadcrumbs, only: %i[show update]

  def show
    load_page
    @form_key = FamilyAiKey.new(provider: @ai_key&.provider || FamilyAiKey::PROVIDERS.keys.first)
  end

  # Adds the key, or replaces the saved one. It's checked with the provider
  # first, and nothing changes when the check fails. Without a new key, only
  # the features a saved key serves change.
  def update
    @form_key = Current.family.ai_key || Current.family.build_ai_key
    @form_key.assign_attributes(features_only? ? ai_key_params.slice(:features) : ai_key_params)

    if @form_key.verify_and_save
      redirect_to settings_ai_key_path, notice: t(features_only? ? ".features_saved" : ".saved")
    else
      load_page
      @form_key.api_key = nil
      render :show, status: :unprocessable_entity
    end
  end

  def destroy
    Current.family.ai_key&.destroy!
    redirect_to settings_ai_key_path, notice: t(".removed")
  end

  private
    def set_breadcrumbs
      @breadcrumbs = [ [ t("breadcrumbs.home"), root_path ], [ t("settings.ai_keys.show.title"), nil ] ]
    end

    def load_page
      @ai_key = FamilyAiKey.find_by(family: Current.family)
      @usage = Ai::UsageSummary.new(Current.family)
    end

    def features_only?
      Current.family.ai_key.present? && params.dig(:family_ai_key, :api_key).blank?
    end

    def ai_key_params
      params.require(:family_ai_key).permit(:provider, :api_key, :model, features: [])
    end
end
