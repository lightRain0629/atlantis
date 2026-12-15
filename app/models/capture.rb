# What a person said, typed or photographed, parsed into operations that become
# finance records once confirmed (or straight away, when Capture::AutoSavePolicy
# allows it). The contract is docs/personal/capture-api.md.
class Capture < ApplicationRecord
  # Sources an API client may name; "assistant" is the chat and MCP tools.
  CLIENT_SOURCES = %w[app siri shortcut share api].freeze
  SOURCES = (CLIENT_SOURCES + %w[assistant]).freeze
  MODES = %w[auto draft].freeze
  # Where a capture's operations were parsed: on the server (by the LLM, or
  # the stub when AI is unavailable), on the phone, which sends them with
  # create, or by the chat or MCP assistant that called record_capture.
  DEVICE_PARSERS = %w[device:rules device:apple_fm device:local_model].freeze
  CLIENT_PARSERS = (DEVICE_PARSERS + %w[assistant]).freeze
  PARSERS = (%w[server:llm server:stub] + CLIENT_PARSERS).freeze
  MAX_OPERATIONS = 20
  UNDO_WINDOW = 7.days
  # A capture still "parsing" after this long was abandoned (its process died),
  # so a retry may parse it again. Longer than any parser call should take.
  PARSE_TIMEOUT = 2.minutes
  RETRY_AFTER_SECONDS = 2

  # Errors a client can act on, rendered by the API as { error: code, message:, errors: }.
  class Error < StandardError
    attr_reader :errors

    def initialize(message = nil, errors: nil)
      super(message || default_message)
      @errors = errors || [ self.message ]
    end

    def code = raise(NotImplementedError)
    def status = raise(NotImplementedError)
    def default_message = code.humanize
  end

  class NotEditableError < Error
    def code = "capture_not_editable"
    def status = :conflict
    def default_message = "Only draft captures can be changed"
  end

  class NeedsInputError < Error
    def code = "capture_needs_input"
    def status = :conflict
    def default_message = "Answer the capture's questions before confirming it"
  end

  class NotUndoableError < Error
    def code = "capture_not_undoable"
    def status = :conflict
    def default_message = "Only saved captures can be undone"
  end

  class UndoWindowExpiredError < Error
    def code = "undo_window_expired"
    def status = :conflict
    def default_message = "Captures can only be undone within #{UNDO_WINDOW.inspect}"
  end

  # `details` describe known problems for clients to explain in their own
  # words: { operation_index:, field:, code:, message:, ... } (see the API doc).
  class InvalidError < Error
    attr_reader :details

    def initialize(message = nil, errors: nil, details: nil)
      super(message, errors: errors)
      @details = details || []
    end

    def code = "validation_failed"
    def status = :unprocessable_entity
    def default_message = "Capture is invalid"
  end

  class UnsupportedKindError < Error
    def code = "unsupported_kind"
    def status = :unprocessable_entity
  end

  class InProgressError < Error
    def code = "capture_in_progress"
    def status = :conflict
    def default_message = "This capture is still being parsed; retry shortly"
    def retry_after = RETRY_AFTER_SECONDS
  end

  class ParseFailedError < Error
    def code = "parse_failed"
    def status = :bad_gateway
    def default_message = "The capture could not be parsed"
  end

  # The family's own AI key failed. It never falls back to the platform key.
  class FamilyAiKeyFailedError < ParseFailedError
    def initialize(message = nil, reason: nil, errors: nil)
      @reason = reason
      super(message, errors: errors)
    end

    def code = "family_ai_key_failed"

    def default_message
      reason = " (#{@reason.to_s.humanize(capitalize: false)})" if @reason.present?
      if FamilyAiKey::LlmProvider::TRANSIENT_FAILURES.include?(@reason&.to_sym)
        "Your family's AI provider didn't answer#{reason}. Try again in a moment"
      else
        "Your family's AI key did not work#{reason}. Fix the key or remove it in Settings to use the free AI quota again"
      end
    end
  end

  class AccountNotWritableError < Error
    def code = "forbidden"
    def status = :forbidden
    def default_message = "You do not have write access to this account"
  end

  belongs_to :family
  belongs_to :user

  enum :status, {
    parsing: "parsing",
    failed: "failed",
    draft: "draft",
    needs_input: "needs_input",
    auto_saved: "auto_saved",
    confirmed: "confirmed",
    discarded: "discarded"
  }, validate: true

  validates :source, inclusion: { in: SOURCES }
  validates :mode, inclusion: { in: MODES }
  validates :parser, inclusion: { in: PARSERS }, allow_nil: true
  validates :locale, inclusion: { in: ->(_) { I18n.available_locales.map(&:to_s) } }, allow_nil: true
  validate :input_present, on: :create

  scope :newest_first, -> { order(created_at: :desc, id: :desc) }

  class << self
    # The parser create and answer use; tests stub this. Without AI available
    # the LLM parser returns the stub parser's empty draft.
    def parser
      Capture::LlmParser.new
    end

    # Creates a capture for `user`, parses it, and saves it straight away when
    # the auto-save policy allows. A repeated client_ref is a retry of the same
    # request: it returns the earlier capture (parsing it again if that parse
    # failed), or raises InProgressError while the first request still parses.
    # The second value says whether this call created the capture.
    #
    # `operations` parsed on the phone (with `parser`, one of DEVICE_PARSERS)
    # replace the server parse; see Capture::DeviceParser.
    def start!(user:, text:, source: nil, mode: nil, locale: nil, client_ref: nil, operations: nil, parser: nil)
      device_parser = Capture::DeviceParser.new(operations, parser: parser) unless operations.nil?
      client_ref = client_ref.presence
      if client_ref && (existing = user.captures.find_by(client_ref: client_ref))
        return [ existing.resume!(device_parser), false ]
      end

      capture = user.captures.create!(
        family: user.family,
        status: "parsing",
        input_text: text.presence,
        source: source.presence || "api",
        mode: mode.presence || "auto",
        locale: locale.presence,
        client_ref: client_ref
      )
      [ capture.parse_input!(device_parser), true ]
    rescue ActiveRecord::RecordNotUnique
      raise unless client_ref && (existing = user.captures.find_by(client_ref: client_ref))

      [ existing.resume!(device_parser), false ]
    end
  end

  # Parses a failed or abandoned capture again: a create retry with the same
  # client_ref, or an answer with no answers.
  def resume!(with_parser = nil)
    return self unless parsing? || failed?
    raise InProgressError if parsing? && updated_at > PARSE_TIMEOUT.ago

    # One conditional update claims the parse, so concurrent retries can't both run it.
    claimed = self.class.where(id: id)
                        .where("status = 'failed' OR (status = 'parsing' AND updated_at <= ?)", PARSE_TIMEOUT.ago)
                        .update_all(status: "parsing", parse_error: nil, parse_error_code: nil, parse_error_resets_at: nil, updated_at: Time.current)
    raise InProgressError if claimed.zero?

    reload.parse_input!(with_parser)
  end

  # Parses a capture in "parsing". When the parser fails the capture stays,
  # as "failed", so a retry with the same client_ref (or an answer with no
  # answers) parses it again. An unexpected error also marks it failed, so it
  # isn't left in "parsing", and is raised again.
  def parse_input!(with_parser = nil)
    apply_parse_result!(call_parser(with_parser: with_parser), from: %w[parsing])
  rescue ParseFailedError, InvalidError => e
    mark_failed!(e.message, code: e.is_a?(ParseFailedError) ? e.code : nil, resets_at: e.try(:resets_at))
    self
  rescue StandardError
    begin
      mark_failed!(ParseFailedError.new.message)
    rescue StandardError
      # Keep the original error; a stale "parsing" capture is reclaimed after PARSE_TIMEOUT.
    end
    raise
  end

  def editable?
    draft? || needs_input?
  end

  def saved?
    auto_saved? || confirmed?
  end

  # Saved once, then undone: its records are gone.
  def undone?
    discarded? && confirmed_at.present?
  end

  # Adds the person's answers to the parser's context and parses again. If the
  # parser fails the capture is left as it was (502 parse_failed); over the
  # family's daily AI quota it fails instead (quota_exceeded).
  #
  # A failed capture has no questions to answer: an empty `answers` list parses
  # it again, as a create retry with the same client_ref would.
  def answer!(raw_answers)
    return resume! if failed? && raw_answers == []

    ensure_editable!

    all_answers = answers + normalize_answers(raw_answers)
    apply_parse_result!(call_parser(all_answers), answers: all_answers, from: %w[draft needs_input])
  rescue QuotaExceededError => e
    # Nothing can be parsed until the quota resets, so the capture fails as a
    # create would: no questions or operations, its answers kept for the retry.
    mark_failed!(e.message, code: e.code, resets_at: e.resets_at, from: %w[draft needs_input],
                 answers: all_answers, questions: [], operations: [])
    self
  end

  # Replaces the operations after the person edited them, validating them as
  # confirm would, without saving any record.
  def replace_operations!(raw_operations)
    with_lock do
      ensure_editable!

      assign_validated_operations(raw_operations)
      self.speech = build_speech
      save!
    end
  end

  # Creates every operation's records in one database transaction. Confirming
  # an already saved capture returns it unchanged.
  def confirm!(raw_operations = nil)
    recorder = nil

    with_lock do
      next if saved?
      ensure_editable!
      raise NeedsInputError if needs_input?

      assign_validated_operations(raw_operations) unless raw_operations.nil?
      recorder = record_operations!
      update!(status: "confirmed", confirmed_at: Time.current, entry_ids: recorder.entries.map(&:id), speech: build_speech(saved: true))
    end

    after_records_changed(recorder)
    self
  end

  # Deletes the records a confirm or auto-save created. Undoing twice is a no-op.
  def undo!
    destroyed_entries = []

    with_lock do
      next if undone?
      raise NotUndoableError unless saved?
      raise UndoWindowExpiredError if created_at < UNDO_WINDOW.ago

      destroyed_entries = destroy_created_entries!
      update!(status: "discarded", discarded_at: Time.current, entry_ids: [])
    end

    destroyed_entries.each(&:sync_account_later)
    self
  rescue Entry::SplitPartTransferredError
    raise NotUndoableError, "A part of a split created by this capture is linked as a transfer. Remove that transfer first."
  end

  # Throws a draft (or a capture that failed to parse) away. Discarding a
  # discarded draft is a no-op.
  def discard!
    with_lock do
      next if discarded? && confirmed_at.nil?
      raise InProgressError if parsing?
      raise NotEditableError unless editable? || failed?

      update!(status: "discarded", discarded_at: Time.current)
    end
    self
  end

  def operation_objects(raw = operations)
    Array(raw).each_with_index.map { |op, index| Capture::Operation.new(op, index: index) }
  end

  def entries
    Entry.joins(:account).where(accounts: { family_id: family_id }, id: entry_ids)
  end

  # Uploaded files come with A4c; until then create refuses them (415).
  def files
    []
  end

  def effective_locale
    locale.presence || user.locale.presence || I18n.default_locale.to_s
  end

  private
    def ensure_editable!
      raise InProgressError if parsing?
      raise NotEditableError unless editable?
    end

    # Runs the parser outside any lock, since it may be slow. Parser errors
    # are logged for support and raised as ParseFailedError.
    def call_parser(parser_answers = answers, with_parser: nil)
      self.answers = parser_answers
      (with_parser || self.class.parser).call(self).to_h.symbolize_keys
    rescue QuotaExceededError
      raise # an expected limit, not a parser failure to log
    rescue StandardError => e
      DebugLogEntry.capture(
        category: "capture",
        level: "error",
        message: "Capture #{id} could not be parsed: #{e.class}: #{e.message}",
        source: "capture_parser",
        family: family,
        user: user,
        metadata: { capture_id: id, capture_source: source }
      )
      raise e.is_a?(ParseFailedError) ? e : ParseFailedError
    ensure
      restore_attributes
    end

    # Writes a parse result if the capture is still in one of the `from`
    # statuses, then auto-saves when allowed. A parser that returns
    # `auto_save: false` keeps the result a draft whatever the policy says.
    def apply_parse_result!(result, from:, answers: self.answers)
      with_lock do
        raise NotEditableError unless from.include?(status)

        self.answers = answers
        self.operations = normalize_operations(result[:operations])
        self.questions = normalize_questions(result[:questions])
        self.status = questions.any? ? "needs_input" : "draft"
        self.speech = result[:speech].presence || build_speech
        # The LLM's and the phone's results name their parser; the stub's doesn't.
        self.parser = result[:parser].presence || "server:stub"
        save!
      end

      auto_save! if result.fetch(:auto_save, true) && Capture::AutoSavePolicy.new(self).auto_save?
      self
    end

    def mark_failed!(message, code: nil, resets_at: nil, from: %w[parsing], **changes)
      reload.with_lock do
        next unless from.include?(status)

        speech_key = code == QuotaExceededError::CODE ? "quota_exceeded" : "failed"
        update!(status: "failed", parse_error: message, parse_error_code: code, parse_error_resets_at: resets_at,
                speech: I18n.with_locale(effective_locale) { I18n.t("captures.speech.#{speech_key}") }, **changes)
      end
    end

    def input_present
      errors.add(:base, "text or files are required") if input_text.blank?
    end

    def auto_save!
      recorder = nil

      with_lock do
        next unless editable?

        recorder = record_operations!
        now = Time.current
        update!(status: "auto_saved", auto_saved_at: now, confirmed_at: now, entry_ids: recorder.entries.map(&:id), speech: build_speech(saved: true))
      end

      after_records_changed(recorder)
    rescue Error, ActiveRecord::RecordNotFound
      # The policy only reads the operations; anything the records refuse stays
      # a draft for the person to confirm.
      reload
    end

    def record_operations!
      ops = operation_objects
      raise InvalidError.new("Capture has no operations") if ops.empty?

      resolved = Capture::OperationResolver.new(family: family, user: user, locale: effective_locale).resolve!(ops)
      Capture::Recorder.new(self, resolved).tap(&:record!)
    end

    def assign_validated_operations(raw_operations)
      raise InvalidError, "operations must be an array" unless raw_operations.is_a?(Array)

      normalized = normalize_operations(raw_operations)
      Capture::OperationResolver.new(family: family, user: user, locale: effective_locale).resolve!(operation_objects(normalized))
      self.operations = normalized
    end

    def normalize_operations(raw)
      ops = Array(raw)
      raise InvalidError, "A capture can have at most #{MAX_OPERATIONS} operations" if ops.size > MAX_OPERATIONS

      matcher = Capture::AutoSavePolicy.new(self)
      operation_objects(ops).map do |op|
        op.normalized(family: family, locale: effective_locale, recurring_match: matcher.recurring_match(op))
      end
    end

    def normalize_questions(raw)
      Array(raw).filter_map.with_index do |question, i|
        question = question.to_h.stringify_keys
        next if question["text"].blank?

        {
          "id" => question["id"].presence&.to_s || "q#{i + 1}",
          "text" => question["text"].to_s,
          "options" => Array(question["options"]).map(&:to_s),
          "operation_index" => question["operation_index"]&.to_i
        }
      end
    end

    def normalize_answers(raw)
      raise InvalidError, "answers must be a non-empty array" unless raw.is_a?(Array) && raw.any?

      question_ids = questions.map { |q| q["id"] }
      raw.map do |answer|
        answer = answer.respond_to?(:to_unsafe_h) ? answer.to_unsafe_h : answer
        raise InvalidError, "Each answer needs question_id and text" unless answer.is_a?(Hash)

        answer = answer.stringify_keys
        raise InvalidError, "Each answer needs question_id and text" if answer["question_id"].blank? || answer["text"].blank?
        raise InvalidError, "Unknown question_id #{answer['question_id']}" unless question_ids.include?(answer["question_id"].to_s)

        { "question_id" => answer["question_id"].to_s, "text" => answer["text"].to_s }
      end
    end

    def build_speech(saved: false)
      return questions.first["text"] if !saved && questions.any?

      I18n.with_locale(effective_locale) do
        summaries = operation_objects.map { |op| op.summary(family: family, locale: effective_locale) }.compact_blank
        next I18n.t("captures.speech.empty") if summaries.empty?

        I18n.t(saved ? "captures.speech.saved" : "captures.speech.draft", summary: summaries.join("; "))
      end
    end

    def destroy_created_entries!
      entries.includes(:account).map(&:account).uniq.each do |account|
        # A person's debt account (A3) was created by confirm on the user's behalf.
        next if account.try(:counterparty_debt?)
        raise AccountNotWritableError unless AccountPolicy.new(user, account).permits?(:write)
      end

      # Destroying one leg of a transfer destroys the transfer with its fee
      # legs, so each entry is looked up again before it is destroyed.
      entry_ids.filter_map do |entry_id|
        entry = Entry.joins(:account).where(accounts: { family_id: family_id }).find_by(id: entry_id)
        next unless entry

        entry.destroy_unless_split_part_transferred!
        entry
      end
    end

    def after_records_changed(recorder)
      return unless recorder

      recorder.entries.each(&:sync_account_later)
      recorder.rule_entries.each(&:apply_immediate_rules_later)
    end
end
