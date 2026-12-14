# The user's recent captures from any source (phone, Siri, chat, MCP), newest
# first, so a model can find one to confirm or undo.
class Assistant::Function::GetCaptures < Assistant::Function
  include Assistant::Function::CaptureSupport

  MAX_LIMIT = 50

  class << self
    def name
      "get_captures"
    end

    def description
      <<~INSTRUCTIONS
        Lists the user's recent captures (things recorded from a sentence on the phone, by Siri,
        in this chat or over MCP), newest first, with their status and operation summaries. Use
        it to find a capture to confirm or undo when you don't have its id, or to check what was
        recorded recently. `status` filters: draft (waiting for confirmation), needs_input,
        saved (auto_saved or confirmed), discarded, failed.
      INSTRUCTIONS
    end
  end

  def strict_mode?
    false
  end

  def params_schema
    build_schema(
      properties: {
        status: { type: "string", enum: %w[draft needs_input saved discarded failed], description: "Optional filter." },
        limit: { type: "integer", description: "How many, 1-#{MAX_LIMIT}. Defaults to 10." }
      }
    )
  end

  def call(params = {})
    scope = user.captures.where(family_id: family.id).order(created_at: :desc)
    case params["status"].presence
    when nil then nil
    when "saved" then scope = scope.where(status: %w[auto_saved confirmed])
    when "draft", "needs_input", "discarded", "failed" then scope = scope.where(status: params["status"])
    else return error("invalid_status", "status must be one of draft, needs_input, saved, discarded, failed.")
    end

    limit = params["limit"].present? ? params["limit"].to_i.clamp(1, MAX_LIMIT) : 10
    timezone = family.timezone.presence || "UTC"
    {
      success: true,
      captures: scope.limit(limit).map do |capture|
        capture_result(capture).except(:success, :next_step).merge(
          source: capture.source,
          created_at: capture.created_at.in_time_zone(timezone).iso8601
        )
      end
    }
  end
end
