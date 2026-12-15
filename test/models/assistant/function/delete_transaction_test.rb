require "test_helper"

class Assistant::Function::DeleteTransactionTest < ActiveSupport::TestCase
  include EntriesTestHelper

  setup do
    @user = users(:family_admin)
    @transaction = transactions(:one)
    @function = Assistant::Function::DeleteTransaction.new(@user)
  end

  test "deletes a transaction and its ledger entry" do
    entry_id = @transaction.entry.id

    result = @function.call("id" => @transaction.id)

    assert_equal true, result[:success]
    assert_equal true, result[:deleted]
    assert_equal @transaction.id, result[:transaction][:id]
    assert_equal entry_id, result[:transaction][:entry_id]

    # The transaction and its root entry are both gone.
    assert_nil Transaction.find_by(id: @transaction.id)
    assert_nil Entry.find_by(id: entry_id)
  end

  test "returns not_found for an unknown id" do
    result = @function.call("id" => "00000000-0000-0000-0000-000000000000")

    assert_equal false, result[:success]
    assert_equal "not_found", result[:error]
  end

  test "returns not_found when the account_id guard does not match" do
    other_account = accounts(:other_asset)

    result = @function.call("id" => @transaction.id, "account_id" => other_account.id)

    assert_equal false, result[:success]
    assert_equal "not_found", result[:error]

    # The guard mismatched, so nothing was deleted.
    assert Transaction.exists?(@transaction.id)
  end

  test "does not let read-only collaborators delete transactions" do
    transaction = transactions(:transfer_in)
    function = Assistant::Function::DeleteTransaction.new(users(:family_member))

    result = function.call("id" => transaction.id)

    assert_equal false, result[:success]
    assert_equal "not_found", result[:error]
    assert Transaction.exists?(transaction.id)
  end

  test "does not let a user from a different family delete a transaction" do
    # josh belongs to the `empty` family; the transaction belongs to
    # `dylan_family`. Cross-family ids are structurally unresolvable and must
    # not leak existence.
    function = Assistant::Function::DeleteTransaction.new(users(:josh))

    result = function.call("id" => @transaction.id)

    assert_equal false, result[:success]
    assert_equal "not_found", result[:error]
    assert Transaction.exists?(@transaction.id)
  end

  test "rejects deleting a split child transaction" do
    Entry.any_instance.stubs(:split_child?).returns(true)

    result = @function.call("id" => @transaction.id)

    assert_equal false, result[:success]
    assert_equal "split_child", result[:error]
    assert Transaction.exists?(@transaction.id)
  end

  test "refuses deleting a split whose part is linked as a transfer" do
    parent = create_transaction(account: accounts(:depository), amount: 100, name: "Mortgage")
    part = parent.split!([ { name: "Principal", amount: 60 }, { name: "Interest", amount: 40 } ]).first
    transfer = link_split_part_to_loan(part)

    result = @function.call("id" => parent.transaction.id)

    assert_equal false, result[:success]
    assert_equal "split_part_transferred", result[:error]
    assert Entry.exists?(parent.id)
    assert Transfer.exists?(transfer.id)
  end

  test "returns delete_aborted when a before_destroy guard aborts the destroy" do
    Entry.any_instance.stubs(:destroy!).raises(ActiveRecord::RecordNotDestroyed)

    result = @function.call("id" => @transaction.id)

    assert_equal false, result[:success]
    assert_equal "delete_aborted", result[:error]
    assert Transaction.exists?(@transaction.id)
  end

  test "reports deleted with a warning when the post-delete sync fails to enqueue" do
    # The transaction is already destroyed by the time sync_account_later runs,
    # so an enqueue failure must not be reported as a failed deletion.
    Entry.any_instance.stubs(:destroy!)
    Entry.any_instance.stubs(:sync_account_later).raises(StandardError, "job backend unavailable")

    result = @function.call("id" => @transaction.id)

    assert_equal true, result[:success]
    assert_equal true, result[:deleted]
    assert_match(/could not be enqueued/, result[:warning])
  end

  test "a plain delete reports that nothing else changed" do
    result = @function.call("id" => @transaction.id)

    assert_equal [], result[:also_deleted]
    assert_equal [], result[:also_changed]
  end

  test "refuses to delete either side of a transfer alone and describes the transfer" do
    transfer = create_transfer(from_account: accounts(:depository), to_account: accounts(:credit_card), amount: 150)

    [ transfer.outflow_transaction, transfer.inflow_transaction ].each do |leg|
      assert_no_difference [ "Entry.count", "Transfer.count" ] do
        result = @function.call("id" => leg.id)

        assert_equal false, result[:success]
        assert_equal "transfer_leg", result[:error]
        assert_match "delete_transfer: true", result[:message]
        assert_match "unmatch_transfer", result[:message]
        assert_equal transfer.id, result[:transfer][:id]
        assert_equal transfer.outflow_transaction.id, result[:transfer][:outflow][:id]
        assert_equal transfer.inflow_transaction.id, result[:transfer][:inflow][:id]
        assert_equal accounts(:credit_card).name, result[:transfer][:inflow][:account]
        assert_equal [], result[:transfer][:fee_transactions]
      end
    end

    assert_equal "funds_movement", transfer.inflow_transaction.reload.kind
  end

  test "deletes the whole transfer from either side when asked" do
    [ :outflow_transaction, :inflow_transaction ].each do |side|
      transfer = create_transfer(from_account: accounts(:depository), to_account: accounts(:credit_card), amount: 150)
      leg = transfer.public_send(side)
      other = side == :outflow_transaction ? transfer.inflow_transaction : transfer.outflow_transaction

      result = nil
      assert_difference "Entry.count", -2 do
        result = @function.call("id" => leg.id, "delete_transfer" => true)
      end

      assert result[:success], result[:message]
      assert_equal leg.id, result[:transaction][:id]
      assert_equal [ other.id ], result[:also_deleted].map { |row| row[:id] }
      assert_equal [], result[:also_changed]
      assert_nil Transfer.find_by(id: transfer.id)
      assert_nil Transaction.find_by(id: other.id)
    end
  end

  test "deletes a transfer's fee transactions with it and lists them" do
    transfer = create_transfer(from_account: accounts(:depository), to_account: accounts(:credit_card), amount: 150)
    transfer.fee_transactions << create_transaction(account: accounts(:depository), name: "Transfer fee", amount: 2).entryable
    transfer.fee_transactions << create_transaction(account: accounts(:credit_card), name: "Transfer fee", amount: 1).entryable
    fee_ids = transfer.fee_transactions.pluck(:id)

    refused = @function.call("id" => transfer.inflow_transaction.id)
    assert_equal "transfer_leg", refused[:error]
    assert_equal fee_ids.sort, refused[:transfer][:fee_transactions].map { |row| row[:id] }.sort
    assert_match "2 fee transactions", refused[:message]

    result = nil
    assert_difference "Entry.count", -4 do
      result = @function.call("id" => transfer.inflow_transaction.id, "delete_transfer" => "true")
    end

    assert result[:success]
    assert_equal ([ transfer.outflow_transaction.id ] + fee_ids).sort, result[:also_deleted].map { |row| row[:id] }.sort
    assert_match "both sides and 2 fee transactions", result[:message]
    assert_empty Transaction.where(id: fee_ids)
  end

  test "deletes a fee transaction alone and keeps its transfer" do
    transfer = create_transfer(from_account: accounts(:depository), to_account: accounts(:credit_card), amount: 150)
    fee = create_transaction(account: accounts(:depository), name: "Transfer fee", amount: 2).entryable
    transfer.fee_transactions << fee

    result = @function.call("id" => fee.id)

    assert result[:success], result[:message]
    assert_nil Transaction.find_by(id: fee.id)
    assert Transfer.exists?(transfer.id)
    assert_equal "funds_movement", transfer.inflow_transaction.reload.kind
  end

  test "an unrecognized delete_transfer value does not count as yes" do
    transfer = create_transfer(from_account: accounts(:depository), to_account: accounts(:credit_card), amount: 150)

    result = @function.call("id" => transfer.outflow_transaction.id, "delete_transfer" => "no")

    assert_equal "transfer_leg", result[:error]
    assert Transfer.exists?(transfer.id)
  end

  test "deleting a whole transfer needs write access to both accounts" do
    # family_member has full control of the checking account but only reads the card.
    transfer = create_transfer(from_account: accounts(:depository), to_account: accounts(:credit_card), amount: 150)
    function = Assistant::Function::DeleteTransaction.new(users(:family_member))

    result = nil
    assert_no_difference [ "Entry.count", "Transfer.count" ] do
      result = function.call("id" => transfer.outflow_transaction.id, "delete_transfer" => true)
    end

    assert_equal "transfer_not_writable", result[:error]
  end

  test "deletes a side of a pending match and reports the unlinked match" do
    transfer = create_transfer(from_account: accounts(:depository), to_account: accounts(:credit_card), amount: 150)
    transfer.update!(status: "pending")
    transfer.outflow_transaction.update!(kind: "standard")
    transfer.inflow_transaction.update!(kind: "standard")

    result = nil
    assert_difference "Entry.count", -1 do
      result = @function.call("id" => transfer.outflow_transaction.id)
    end

    assert result[:success]
    assert_equal [ transfer.inflow_transaction.id ], result[:also_changed].map { |row| row[:id] }
    assert_equal "standard", transfer.inflow_transaction.reload.kind
    assert_nil Transfer.find_by(id: transfer.id)
  end

  test "points a record a capture saved to undo_capture" do
    capture = saved_capture(entry_ids: [ @transaction.entry.id ])

    result = nil
    assert_no_difference "Entry.count" do
      result = @function.call("id" => @transaction.id)
    end

    assert_equal "capture_record", result[:error]
    assert_equal capture.id, result[:capture_id]
    assert_match "undo_capture with capture_id #{capture.id}", result[:message]
    assert_match "ignore_capture: true", result[:message]
  end

  test "points a transfer a capture saved to undo_capture before asking about the transfer" do
    transfer = create_transfer(from_account: accounts(:depository), to_account: accounts(:credit_card), amount: 150)
    capture = saved_capture(entry_ids: [ transfer.outflow_transaction.entry.id, transfer.inflow_transaction.entry.id ])

    result = @function.call("id" => transfer.inflow_transaction.id)

    assert_equal "capture_record", result[:error]
    assert_equal capture.id, result[:capture_id]
    assert Transfer.exists?(transfer.id)
  end

  test "ignore_capture deletes a capture's record" do
    saved_capture(entry_ids: [ @transaction.entry.id ])

    result = @function.call("id" => @transaction.id, "ignore_capture" => true)

    assert result[:success]
    assert_nil Transaction.find_by(id: @transaction.id)
  end

  test "a capture past its undo window does not block the delete" do
    saved_capture(entry_ids: [ @transaction.entry.id ], created_at: (Capture::UNDO_WINDOW + 1.day).ago)

    result = @function.call("id" => @transaction.id)

    assert result[:success]
  end

  test "another family member's capture does not block the delete" do
    saved_capture(entry_ids: [ @transaction.entry.id ], user: users(:family_member))

    result = @function.call("id" => @transaction.id)

    assert result[:success]
  end

  private
    def saved_capture(entry_ids:, user: @user, created_at: 1.hour.ago)
      Capture.create!(
        family: user.family, user: user, status: "confirmed", source: "assistant", mode: "auto",
        input_text: "test capture", entry_ids: entry_ids, confirmed_at: created_at, created_at: created_at,
        operations: [ { "index" => 0, "kind" => "expense", "summary" => "Coffee 25 USD" } ]
      )
    end
end
