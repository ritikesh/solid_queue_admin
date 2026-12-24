# frozen_string_literal: true

module SolidQueueAdmin
  # Keyset pagination by an integer id, newest (highest id) first. `before:` pages towards older rows,
  # `after:` towards newer ones; each reads at most per_page + 1 ids from an index.
  module Keyset
    module_function

    def cursor(value, name = :cursor)
      return nil if value.nil? || value == ""

      Integer(value.to_s, exception: false) || raise(InvalidRequest.new("#{name} must be an id", code: :invalid))
    end

    # Yields the page's ids, newest first, and wraps what the block returns (values responding to #id)
    # in a Page.
    def page(relation, column, before:, after:, per_page:)
      before = cursor(before, :before)
      after = cursor(after, :after)

      ids = if after
        relation.where(column.gt(after)).reorder(column.asc).limit(per_page + 1).pluck(column)
      else
        (before ? relation.where(column.lt(before)) : relation).reorder(column.desc).limit(per_page + 1).pluck(column)
      end

      more = ids.size > per_page
      ids = ids.first(per_page)
      ids.reverse! if after
      items = ids.empty? ? [] : yield(ids)

      if after
        Page.new(items: items, per_page: per_page, prev_cursor: more ? items.first&.id : nil, next_cursor: items.last&.id || after)
      else
        Page.new(items: items, per_page: per_page, next_cursor: more ? items.last&.id : nil, prev_cursor: before ? (items.first&.id || before) : nil)
      end
    end
  end
end
