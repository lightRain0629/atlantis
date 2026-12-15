# Finds the user's saved captures that created given ledger entries, so the
# transaction tools can point the model at undo_capture (which takes back every
# record a capture saved) instead of deleting a capture's record on its own.
# Only the user's own captures, as undo_capture and get_captures see them.
module Assistant::Function::CaptureEntries
  private
    def saved_captures_for_entries(entry_ids)
      entry_ids = Array(entry_ids).compact
      return Capture.none if entry_ids.empty?

      user.captures
        .where(family_id: family.id, status: %w[auto_saved confirmed])
        .where("captures.entry_ids && ARRAY[?]::uuid[]", entry_ids)
    end

    # { entry_id => capture_id } for the entries one of the user's saved captures created.
    def capture_ids_by_entry(entry_ids)
      saved_captures_for_entries(entry_ids).pluck(:id, :entry_ids).each_with_object({}) do |(capture_id, ids), map|
        ids.each { |entry_id| map[entry_id] = capture_id }
      end
    end

    # The newest of the user's captures that created any of these entries and
    # can still be undone.
    def undoable_capture_for_entries(entry_ids)
      saved_captures_for_entries(entry_ids).where(created_at: Capture::UNDO_WINDOW.ago..).newest_first.first
    end
end
