# frozen_string_literal: true

json.captures @captures do |capture|
  json.partial! "capture", capture: capture
end

json.pagination do
  json.page @pagy.page
  json.per_page @per_page
  json.total_count @pagy.count
  json.total_pages @pagy.pages
end
