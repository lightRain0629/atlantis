# frozen_string_literal: true

# DeleteTransaction — a Sure Assistant MCP tool that permanently deletes a
# transaction, mirroring the native Api::V1::TransactionsController#destroy.
#
# ID contract: takes the SAME id that create_transaction returns, which is the
# Transaction UUID (serialize returns `id: transaction.id`). It resolves the
# Transaction, then destroys the Transaction's root ledger Entry — the exact
# record the native controller destroys — which cascades to the Transaction
# child via `delegated_type :entryable, dependent: :destroy`.
#
# Authorization: the *** endpoint enforces a single `read_write` OAuth scope
# for every tool, so this tool enforces the *write* gate itself by resolving
# only through accounts the user can write to (owner or full_control share),
# consistent with CreateTransaction. A read-only shared account, a cross-family
# id, or an unknown id all resolve to a safe `not_found` without leaking
# whether the record exists.
#
# Unlike the UI, which shows the user the leg it leaves behind, it does not
# delete one side of a transfer alone: the other side would silently become
# income or spending. It refuses and describes the transfer, or deletes all of
# it with delete_transfer: true. A record a still-undoable capture saved points
# to undo_capture unless ignore_capture: true.

class Assistant::Function::DeleteTransaction < Assistant::Function
  include Assistant::Function::TransferSupport
  include Assistant::Function::CaptureEntries

  class << self
    # The tool's stable name; this is the MCP function identifier callers use.
    def name
      "delete_transaction"
    end

    # Human/LLM-facing description of what the tool does and how to call it.
    def description
      <<~INSTRUCTIONS
        Permanently deletes a transaction from the ledger. This is destructive
        and irreversible: the transaction and its ledger entry are removed and
        the account balance is recalculated.

        Use get_transactions first to find the transaction id (the same id
        create_transaction returns). Optionally pass account_id as a guard so a
        mismatched id cannot delete the wrong record.

        It deletes the transaction's root ledger entry, which cascades to the
        transaction. It will not delete a split child transaction individually —
        delete the split parent instead. It will not delete a split while a part
        of it is linked as a transfer; that transfer must be removed first.

        Transfers: a transaction that is one side of a transfer (is_transfer in
        get_transactions, including card and loan payments and debts with a
        person) is not deleted alone, because the other side would become
        ordinary income or spending. The call returns the transfer instead:
        both sides and its fee transactions. To delete all of them, call again
        with delete_transfer: true. To keep the other side, unlink the transfer
        with unmatch_transfer first, then delete this transaction.

        Captures: a transaction that one of the user's captures saved (it has a
        capture_id in get_transactions) is not deleted while the capture can
        still be undone; the call names the capture. Use undo_capture with that
        capture_id, which takes back every record the capture saved. To delete
        only this record and keep the capture's others, call again with
        ignore_capture: true.

        The result lists every other record the call deleted or changed in
        also_deleted and also_changed.
      INSTRUCTIONS
    end
  end

  # This tool is not strict: it validates its own inputs and returns structured
  # error hashes rather than raising, so a bad call is reported to the model.
  def strict_mode?
    false
  end

  # JSON schema of the parameters this tool accepts, exposed to the model.
  def params_schema
    build_schema(
      required: %w[id],
      properties: {
        id: {
          type: "string",
          description: "Transaction ID from get_transactions (the same ID create_transaction returns)."
        },
        account_id: {
          type: "string",
          description: "Optional guard. If provided, the transaction must also belong to this writable account; a mismatch returns not_found."
        },
        delete_transfer: {
          type: "boolean",
          description: "For one side of a transfer: delete the whole transfer, both sides and its fee transactions. Defaults to false, which refuses and describes the transfer."
        },
        ignore_capture: {
          type: "boolean",
          description: "Delete this record even though a capture that can still be undone saved it (undo_capture would take back all of that capture's records). Defaults to false."
        }
      }
    )
  end

  # Tool entry point. Resolves a writable transaction, snapshots it, destroys
  # its root ledger entry (cascading to the transaction), enqueues the
  # post-delete account sync (best-effort), and returns a result hash. Returns
  # { success: true, deleted: true, transaction:, also_deleted:, also_changed: }
  # on success (with an optional :warning if the sync could not be enqueued), or
  # an error hash for not_found / split_child / split_part_transferred /
  # delete_aborted / transfer_leg / capture_record / transfer_not_writable.
  def call(params = {})
    transaction = find_transaction(params["id"], params["account_id"])
    return error("not_found", "No transaction with id '#{params["id"]}' in an account you can write to.") unless transaction

    entry = transaction.entry
    return error("split_child", "Split child transactions cannot be deleted individually. Delete the split parent instead.") if entry.split_child?

    # Deleting one side of a transfer destroys the transfer with its fees and
    # turns the other side into ordinary income or spending
    # (Transfer#release_transactions), so the caller has to choose.
    transfer = transaction.transfer
    whole_transfer = transfer.present? && flag?(params["delete_transfer"])
    refuse_leg = transfer.present? && !whole_transfer && single_leg_delete_changes_records?(transfer)

    unless flag?(params["ignore_capture"])
      affected_entry_ids = whole_transfer || refuse_leg ? transfer_entries(transfer).map(&:id) : [ entry.id ]
      capture = undoable_capture_for_entries(affected_entry_ids)
      return capture_refusal(capture) if capture
    end

    return transfer_refusal(transfer) if refuse_leg
    return delete_whole_transfer(transaction) if whole_transfer

    # Only a pending match without fees gets here with a transfer: it never
    # changed the other side's kind, so the link is all that goes with it.
    also_changed = transfer ? [ unlinked_match(transaction, transfer) ] : []

    # Snapshot before destruction so the response never reads destroyed
    # associations or triggers lazy loads on a deleted record.
    snapshot = serialize(transaction, entry)

    # 1) Destroy. Entry is the delegated_type root record; destroy! cascades
    #    to the Transaction child (delegated_type ... dependent: :destroy) and
    #    wraps itself in a transaction (atomic: fully destroyed or it raises).
    #    This is the exact record and the same refusal as the native destroy
    #    action: a split whose part is a transfer leg is not deleted.
    begin
      entry.destroy_unless_split_part_transferred!
    rescue Entry::SplitPartTransferredError
      return error("split_part_transferred", "A part of this split is linked as a transfer. Remove that transfer before you delete the transaction.")
    rescue ActiveRecord::RecordNotDestroyed
      # A before_destroy guard aborted the destroy (e.g. a split child that
      # slipped past the pre-check, or another constraint). `throw :abort` in
      # a before_destroy makes destroy! raise RecordNotDestroyed — the record
      # was NOT deleted.
      return error("delete_aborted", "Deletion was aborted by a record constraint; the transaction was not deleted.")
    end

    # 2) Recalculate the account balance/sync window. This is best-effort: the
    #    transaction is ALREADY deleted at this point, so a failure here must
    #    NOT be reported as a failed deletion. sync_account_later is
    #    destroyed?-safe (reads the still-loaded in-memory account).
    sync_warning = nil
    begin
      entry.sync_account_later
    rescue StandardError => e
      sync_warning = "Transaction deleted, but the post-delete account sync could not be enqueued (#{e.class}). The balance will recalculate on the next sync."
    end

    message = "Deleted #{snapshot[:name]} (#{snapshot[:amount_formatted]} on #{snapshot[:date]})."
    message += " Its pending transfer match was removed; the other transaction is unchanged." if also_changed.any?
    response = {
      success: true,
      deleted: true,
      transaction: snapshot,
      also_deleted: [],
      also_changed: also_changed,
      message: message
    }
    response[:warning] = sync_warning if sync_warning
    response
  end

  private
    # Resolve a Transaction by id, scoped to accounts the user can WRITE to
    # (owner or full_control share) — the same write gate CreateTransaction
    # uses. `merge(Account.writable_by(user))` is the native set_transaction
    # pattern (which uses accessible_by) tightened to the write set, so a
    # read-only shared account simply yields nil -> not_found. An optional
    # account_id narrows the query so a mismatched id cannot delete the wrong
    # record. Returns nil if the id is not a valid UUID or is not found.
    def find_transaction(id, account_id)
      return nil unless valid_uuid?(id)

      query = family.transactions
        .joins(entry: :account)
        .merge(Account.writable_by(user))

      if account_id.present?
        return nil unless valid_uuid?(account_id)

        query = query.where(entries: { account_id: account_id })
      end

      query.find_by(id: id)
    end

    # Shape a Transaction (and its root entry) into the result hash returned to
    # the caller. Called BEFORE destruction so the response carries a complete
    # snapshot of what was deleted.
    def serialize(transaction, entry)
      {
        id: transaction.id,
        entry_id: entry.id,
        account_id: entry.account_id,
        name: entry.name,
        date: entry.date,
        amount: entry.amount.to_s,
        amount_formatted: format_money(entry),
        currency: entry.currency,
        type: entry.classification
      }
    end

    # Human-formatted money string for the entry's amount and currency, with a
    # plain "amount currency" fallback if formatting fails.
    def format_money(entry)
      entry.amount_money.format
    rescue StandardError
      "#{entry.amount} #{entry.currency}"
    end

    # Build a standard error result hash: { success: false, error:, message: }.
    def error(key, message)
      { success: false, error: key, message: message }
    end

    # Only a literal true (or "true") opts in: these flags widen a destructive
    # call, so an unrecognized value must not count as yes.
    def flag?(value)
      value == true || value.to_s.strip.casecmp?("true")
    end

    # A confirmed transfer gave both sides transfer kinds, and fee transactions
    # go with any transfer, so deleting one side alone changes other records.
    # A pending match changed neither side.
    def single_leg_delete_changes_records?(transfer)
      transfer.confirmed? || transfer.fee_transactions.exists?
    end

    def transfer_entries(transfer)
      [ transfer.outflow_transaction, transfer.inflow_transaction, *transfer.fee_transactions ].filter_map(&:entry)
    end

    def transfer_refusal(transfer)
      fees = transfer.fee_transactions.to_a
      fee_text = fees.any? ? " and its #{fees.size} fee #{"transaction".pluralize(fees.size)}" : ""
      {
        success: false,
        error: "transfer_leg",
        transfer: serialize_transfer(transfer, fees),
        message: "Nothing was deleted. This transaction is one side of #{transfer.name}; deleting only this side would " \
          "turn the other side into ordinary income or spending. To delete the whole transfer (both sides#{fee_text}), " \
          "call delete_transaction again with delete_transfer: true. To keep the other side, unlink the transfer with " \
          "unmatch_transfer, then delete this transaction."
      }
    end

    def capture_refusal(capture)
      count = capture.entry_ids.size
      {
        success: false,
        error: "capture_record",
        capture_id: capture.id,
        capture_text: capture.input_text,
        capture_records: capture.operations.filter_map { |op| op["summary"].presence },
        message: "Nothing was deleted. Capture #{capture.id} (\"#{capture.input_text}\") saved this record. To take it " \
          "back, call undo_capture with capture_id #{capture.id}; that deletes all #{count} #{"record".pluralize(count)} " \
          "the capture saved. To delete only this record and keep the capture's others, call delete_transaction again " \
          "with ignore_capture: true."
      }
    end

    # Deletes both sides of the transaction's transfer and its fee transactions
    # in one database transaction. Both accounts must be writable.
    def delete_whole_transfer(transaction)
      outcome = nil

      Transfer.uncached do
        Transfer.transaction do
          # The transfer row is locked before its transactions, the order
          # Transfer#destroy takes them in.
          locked = scoped_transfers.lock.find_by(id: transaction.transfer.id)
          unless locked
            outcome = error("transfer_not_writable", "Nothing was deleted. The other side of this transfer is in an account you can't change, or the transfer was removed meanwhile.")
            next
          end

          legs = [ locked.outflow_transaction, locked.inflow_transaction ]
          if legs.any? { |leg| leg.entry.split_child? }
            outcome = error("split_child", "Nothing was deleted. A side of this transfer is part of a split. Unlink the transfer with unmatch_transfer, then delete this transaction.")
            next
          end

          others = legs.reject { |leg| leg.id == transaction.id } + locked.fee_transactions.to_a
          outcome = {
            name: locked.name,
            snapshot: serialize(transaction, transaction.entry),
            also_deleted: others.map { |other| serialize_related(other) },
            # Destroying one side destroys the transfer with its fees and
            # releases the other side, so each side is looked up again.
            entries: legs.filter_map { |leg| Entry.find_by(id: leg.entry.id)&.tap(&:destroy_unless_split_part_transferred!) }
          }
        end
      end
      return outcome if outcome[:success] == false

      sync_warning = nil
      begin
        outcome[:entries].each(&:sync_account_later)
      rescue StandardError => e
        sync_warning = "Transfer deleted, but the post-delete account sync could not be enqueued (#{e.class}). Balances will recalculate on the next sync."
      end

      snapshot = outcome[:snapshot]
      fee_count = outcome[:also_deleted].size - 1
      fee_text = fee_count.positive? ? " and #{fee_count} fee #{"transaction".pluralize(fee_count)}" : ""
      response = {
        success: true,
        deleted: true,
        transaction: snapshot,
        also_deleted: outcome[:also_deleted],
        also_changed: [],
        message: "Deleted #{outcome[:name]} (#{snapshot[:amount_formatted]} on #{snapshot[:date]}): both sides#{fee_text}."
      }
      response[:warning] = sync_warning if sync_warning
      response
    rescue Entry::SplitPartTransferredError
      error("split_part_transferred", "Nothing was deleted. A side of this transfer is a split with a part linked as another transfer.")
    rescue ActiveRecord::RecordNotDestroyed
      error("delete_aborted", "Deletion was aborted by a record constraint; nothing was deleted.")
    end

    def unlinked_match(transaction, transfer)
      other = transfer.inflow_transaction_id == transaction.id ? transfer.outflow_transaction : transfer.inflow_transaction
      { id: other.id, change: "pending transfer match removed; the transaction itself is unchanged" }
    end

    def serialize_transfer(transfer, fees)
      {
        id: transfer.id,
        name: transfer.name,
        status: transfer.status,
        outflow: serialize_related(transfer.outflow_transaction),
        inflow: serialize_related(transfer.inflow_transaction),
        fee_transactions: fees.map { |fee| serialize_related(fee) }
      }
    end

    # Another record a delete touches. Its account is named only when the user
    # can see it, as get_transactions does for transfer_account.
    def serialize_related(transaction)
      entry = transaction.entry
      row = serialize(transaction, entry).merge(kind: transaction.kind)
      if accessible_account_ids.include?(entry.account_id)
        row[:account] = entry.account.name
      else
        row.delete(:account_id)
      end
      row
    end

    def accessible_account_ids
      @accessible_account_ids ||= user.accessible_accounts.pluck(:id)
    end
end
