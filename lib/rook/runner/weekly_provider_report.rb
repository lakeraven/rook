# frozen_string_literal: true

require "bigdecimal"
require "date"

module Rook
  module Runner
    # Weekly counts per provider from encounter and appointment extracts, and
    # their comparison with the numbers a site already published (#168).
    #
    # Counting rules, all set in the site config:
    # - A week runs Monday to Sunday and is named by its Monday.
    # - Completed visits: encounter rows whose status equals completed_status.
    # - No-shows: appointment rows whose status equals no_show_status.
    # - Work RVUs: the sum of work RVUs on appointment rows whose status
    #   equals completed_status.
    #
    # Small counts: any count above 0 and under small_count is shown as
    # "fewer than N", and work RVUs are hidden when visits are that small.
    # The exact values stay in the exact columns, which never leave the site.
    class WeeklyProviderReport
      MATCH = "Match"
      DIFFERS = "Differs"
      NO_PUBLISHED = "no published number"

      ProviderWeek = Data.define(:week_start, :provider_id, :provider_name, :department,
                                 :completed_visits, :no_shows, :work_rvus)

      def self.week_start(date) = date - (date.cwday - 1)

      attr_reader :rules

      def initialize(encounters:, appointments:, rules:)
        @rules = rules
        @rows = build(encounters, appointments)
      end

      # One ProviderWeek per provider and week that has any encounter or
      # appointment, sorted by week then provider id.
      def provider_weeks = @rows

      # Completed visits per week for the whole extract.
      def clinic_weeks
        @rows.group_by(&:week_start).sort.map do |week, rows|
          { week_start: week, completed_visits: rows.sum(&:completed_visits) }
        end
      end

      # Compares each published provider-week row with ours.
      def compare_providers(published)
        by_key = @rows.group_by { |r| [ r.week_start, provider_key(r) ] }
        published.map do |pub|
          key_value = match_by_name? ? pub["provider_name"] : pub["provider_id"]
          ours = by_key.fetch([ pub["week_start"], key_value ], [])
          visits = ours.sum(&:completed_visits)
          no_shows = ours.sum(&:no_shows)
          rvus = ours.sum(BigDecimal("0"), &:work_rvus)
          {
            week_start: pub["week_start"],
            provider_id: pub["provider_id"],
            provider_name: pub["provider_name"],
            published_visits: whole(pub["completed_visits"]),
            our_visits: show_count(visits),
            visits_check: check_count(pub["completed_visits"], visits),
            published_no_shows: whole(pub["no_shows"]),
            our_no_shows: show_count(no_shows),
            no_shows_check: check_count(pub["no_shows"], no_shows),
            published_rvus: pub["work_rvus"],
            our_rvus: show_rvus(rvus, visits),
            rvus_check: check_rvus(pub["work_rvus"], rvus),
            exact_visits: visits,
            exact_no_shows: no_shows,
            exact_rvus: rvus.round(2)
          }
        end
      end

      # Compares published clinic totals with ours, and shows how many of our
      # completed visits belong to providers the published report does not list.
      def compare_clinic(published_clinic, published_providers)
        listed = published_providers.group_by { |p| p["week_start"] }
                                    .transform_values { |rows| rows.map { |p| match_by_name? ? p["provider_name"] : p["provider_id"] }.uniq }
        ours = clinic_weeks.to_h { |w| [ w[:week_start], w[:completed_visits] ] }
        published_clinic.map do |pub|
          week = pub["week_start"]
          all = ours.fetch(week, 0)
          keys = listed.fetch(week, [])
          listed_visits = @rows.select { |r| r.week_start == week && keys.include?(provider_key(r)) }.sum(&:completed_visits)
          {
            week_start: week,
            our_all_visits: show_count(all),
            our_listed_visits: show_count(listed_visits),
            our_not_listed_visits: show_count(all - listed_visits),
            published_total: whole(pub["completed_visits"]),
            total_check: check_count(pub["completed_visits"], all),
            exact_all_visits: all,
            exact_not_listed_visits: all - listed_visits
          }
        end
      end

      private

      def match_by_name? = @rules.fetch("match_providers_by") == "name"

      def provider_key(row) = match_by_name? ? row.provider_name : row.provider_id

      def small = @rules.fetch("small_count")

      def build(encounters, appointments)
        completed = @rules.fetch("completed_status")
        no_show = @rules.fetch("no_show_status")
        acc = Hash.new do |h, k|
          h[k] = { name: nil, department: nil, visits: 0, no_shows: 0, rvus: BigDecimal("0") }
        end

        encounters.each do |row|
          entry = acc[accumulator_key(row)]
          entry[:name] ||= row["provider_name"]
          entry[:department] ||= row["department"]
          entry[:visits] += 1 if row["appt_status"] == completed
        end
        appointments.each do |row|
          entry = acc[accumulator_key(row)]
          entry[:name] ||= row["provider_name"]
          entry[:no_shows] += 1 if row["appt_status"] == no_show
          entry[:rvus] += (row["work_rvu"] || 0) if row["appt_status"] == completed
        end

        acc.sort_by { |key, _| key.map(&:to_s) }.map do |(week, provider_id, _name), e|
          ProviderWeek.new(week_start: week, provider_id: provider_id, provider_name: e[:name],
                           department: e[:department], completed_visits: e[:visits],
                           no_shows: e[:no_shows], work_rvus: e[:rvus])
        end
      end

      # A provider is its ID. Rows with a blank ID are told apart by name, so
      # two providers missing an ID are never merged into one.
      def accumulator_key(row)
        id = row["provider_id"].to_s
        [ self.class.week_start(row["visit_date"]), id, id.empty? ? row["provider_name"].to_s : nil ]
      end

      # Published counts arrive as decimals; show a whole number as one.
      def whole(value) = value && value.frac.zero? ? value.to_i : value

      def show_count(n) = n.positive? && n < small ? "fewer than #{small}" : n

      def show_rvus(rvus, visits) = visits.positive? && visits < small ? "hidden (few visits)" : rvus.round(2)

      def check_count(published, ours)
        return NO_PUBLISHED if published.nil?

        published == ours ? MATCH : DIFFERS
      end

      def check_rvus(published, ours)
        return NO_PUBLISHED if published.nil?

        (published - ours).abs <= BigDecimal(@rules.fetch("rvu_tolerance").to_s) ? MATCH : DIFFERS
      end
    end
  end
end
