# The family spent today's free AI allowance (Ai::Quota), so the capture
# can't be parsed in the cloud until `resets_at`. Capture never lets it reach
# the API as an error response: it keeps the capture as failed with this code
# in parse_error_code and the reset time, and a retry after the reset parses
# it again.
class Capture::QuotaExceededError < Capture::ParseFailedError
  CODE = "quota_exceeded"

  attr_reader :resets_at

  def initialize(message = nil, resets_at:)
    @resets_at = resets_at
    super(message)
  end

  def code = CODE
  def default_message = I18n.t("captures.errors.quota_exceeded")
end
