# typed: strict
# frozen_string_literal: true

module Sponsors
  sig { returns(T::Array[Record]) }
  def self.open_collective
    sponsors = []
    offset = 0
    loop do
      query = <<~GRAPHQL
        query {
          account(slug: "homebrew") {
            orders(limit: 100, offset: #{offset}) {
              totalCount
              nodes {
                status frequency createdAt processedAt lastChargedAt
                amount { valueInCents currency }
                fromAccount { name slug type isIncognito imageUrl(height: 64) }
                tier { description longDescription }
              }
            }
          }
        }
      GRAPHQL
      result = JSON.parse(fetch_response("https://api.opencollective.com/graphql/v2?#{URI.encode_www_form(query:)}"))
      raise "Could not retrieve Open Collective sponsorships: #{result.fetch("errors")}" if result["errors"].present?

      orders = result.fetch("data").fetch("account").fetch("orders")
      sponsors.concat(orders.fetch("nodes").filter_map do |order|
        frequency = order.fetch("frequency")
        next unless eligible_order?(frequency, order["status"], order["lastChargedAt"] || order["processedAt"])

        account = order["fromAccount"]
        next if !account || account["isIncognito"] != false || account["name"].blank?

        slug = account.fetch("slug")
        # These accounts transfer donations collected on the other platforms.
        next if %w[github-sponsors patreon 11004-patreon-5c8ee772].include?(slug)

        amount = order.fetch("amount")
        raise "Expected Open Collective sponsorship amounts in USD." if amount.fetch("currency") != "USD"

        amount_in_dollars = amount.fetch("valueInCents").to_i / 100
        individual = account["type"] == "INDIVIDUAL"
        monthly = frequency == "MONTHLY"
        one_time = frequency == "ONETIME"
        yearly = frequency == "YEARLY"
        {
          name: account.fetch("name"), url: "https://opencollective.com/#{slug}", logo: account["imageUrl"].to_s,
          type: individual ? "User" : "Organization",
          monthly_amount: amount_in_dollars / (monthly ? 1 : BENEFIT_MONTHS),
          tier_descriptions: ([order.dig("tier", "description"), order.dig("tier", "longDescription")].compact +
                              legacy_tier_descriptions(
                                amount_in_dollars / (yearly ? BENEFIT_MONTHS : 1),
                                one_time ? order["processedAt"] : order["createdAt"],
                              )).uniq
        }
      end)
      offset += orders.fetch("nodes").length
      break if offset >= orders.fetch("totalCount")

      raise "Open Collective returned an incomplete sponsorship list." if orders.fetch("nodes").empty?
    end
    sponsors
  end

  sig { params(frequency: String, status: T.nilable(String), paid_at: T.nilable(String)).returns(T::Boolean) }
  def self.eligible_order?(frequency, status, paid_at)
    case frequency
    when "MONTHLY" then return status == "ACTIVE"
    when "YEARLY" then return false if status != "ACTIVE" && status != "CANCELLED"
    when "ONETIME" then return false if status != "PAID"
    else return false
    end
    paid_at.present? && (Date.parse(paid_at) >> BENEFIT_MONTHS) > Date.today
  end
  private_class_method :eligible_order?
end
