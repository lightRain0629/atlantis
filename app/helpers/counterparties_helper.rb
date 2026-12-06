module CounterpartiesHelper
  def people_nav_item
    {
      name: t("layouts.application.nav.people"),
      path: counterparties_path,
      icon: "users",
      icon_custom: false,
      active: page_active?(counterparties_path)
    }
  end

  # "Owes you $30" / "You owe 500 TMT" / "Settled", from the family's side.
  def counterparty_balance_label(balance)
    if balance.settled?
      t("counterparties.balance.settled", currency: balance.currency)
    elsif balance.net.positive?
      t("counterparties.balance.owes_you", amount: balance.net.format)
    else
      t("counterparties.balance.you_owe", amount: balance.net.abs.format)
    end
  end

  def counterparty_balance_class(balance)
    if balance.settled?
      "text-secondary"
    elsif balance.net.positive?
      "text-success"
    else
      "text-destructive"
    end
  end

  # What an entry on a person's debt account did, from the family's side.
  def counterparty_entry_kind(entry)
    kind = if entry.account.loan?
      entry.amount.positive? ? "borrow" : "repay_debt"
    else
      entry.amount.negative? ? "lend" : "collect_debt"
    end
    t("counterparties.kinds.#{kind}")
  end

  # The other side of the transfer that moved this entry, if any.
  def counterparty_entry_other_account(entry)
    transaction = entry.entryable
    return unless transaction.is_a?(Transaction)

    transfer = transaction.transfer_as_inflow || transaction.transfer_as_outflow
    return unless transfer

    transfer.inflow_transaction_id == transaction.id ? transfer.from_account : transfer.to_account
  end

  def debt_kind_options
    Counterparty::DebtRecorder::KINDS.map { |kind| { label: t("counterparties.kinds.#{kind}"), value: kind } }
  end
end
