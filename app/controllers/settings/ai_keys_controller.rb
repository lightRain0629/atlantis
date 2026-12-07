# The family's own AI key (FamilyAiKey): family admins add, replace and remove
# it. The key itself is never shown again after saving, only its last 4
# characters.
class Settings::AiKeysController < ApplicationController
  layout "settings"

  before_action :require_admin!
  before_action :set_breadcrumbs, only: %i[show update]

  def show
    @ai_key = Current.family.ai_key
    @form_key = FamilyAiKey.new(provider: @ai_key&.provider || FamilyAiKey::PROVIDERS.keys.first, model: @ai_key&.model)
  end

  # Adds the key, or replaces the saved one. It's checked with the provider
  # first, and nothing changes when the check fails.
  def update
    @form_key = Current.family.ai_key || Current.family.build_ai_key
    @form_key.assign_attributes(ai_key_params)

    if @form_key.save
      redirect_to settings_ai_key_path, notice: t(".saved")
    else
      @ai_key = FamilyAiKey.find_by(family: Current.family)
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

    def ai_key_params
      params.require(:family_ai_key).permit(:provider, :api_key, :model)
    end
end
