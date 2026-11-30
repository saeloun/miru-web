# frozen_string_literal: true

require "rails_helper"

RSpec.describe WeeklyReminderForMissedEntriesService do
  describe "#process" do
    it "skips users who are unsubscribed from weekly reminders" do
      company = create(:company)
      eligible_user = create(:user, current_workspace_id: company.id)
      unsubscribed_user = create(:user, current_workspace_id: company.id)

      create(:employment, company:, user: eligible_user)
      create(:employment, company:, user: unsubscribed_user)
      eligible_user.add_role :employee, company
      unsubscribed_user.add_role :employee, company

      eligible_preference = create(
        :notification_preference,
        :all_enabled,
        user: eligible_user,
        company:
      )
      create(
        :notification_preference,
        :all_enabled,
        :unsubscribed,
        user: unsubscribed_user,
        company:
      )

      service = described_class.new
      allow(service).to receive(:check_entries_and_send_mail)

      service.process

      expect(service).to have_received(:check_entries_and_send_mail).with(eligible_user, company, eligible_preference)
      expect(service).not_to have_received(:check_entries_and_send_mail).with(unsubscribed_user, company)
    end
  end

  describe "#check_entries_and_send_mail" do
    let(:company) { create(:company, working_hours: "40") }
    let(:user) { create(:user, current_workspace_id: company.id) }
    let(:notification_preference) { create(:notification_preference, :all_enabled, user:, company:) }
    let(:service) { described_class.new }

    before do
      create(:employment, company:, user:, resigned_at: nil)
      user.add_role :employee, company
      allow(service).to receive(:send_mail)
    end

    it "does not send reminder when previous week spans months and total is complete" do
      travel_to Time.zone.local(2026, 4, 6, 14, 0, 0) do
        monday_previous_week = Date.new(2026, 3, 30)

        [0, 1, 2, 3, 4].each do |offset|
          project = create(:project, client: create(:client, company:))
          create(
            :timesheet_entry,
            user:,
            project:,
            duration: 480,
            work_date: monday_previous_week + offset.days
          )
        end

        service.check_entries_and_send_mail(user, company)
      end

      expect(service).not_to have_received(:send_mail)
    end

    it "does not send reminder when previous week exceeds the expected weekly hours" do
      travel_to Time.zone.local(2026, 4, 20, 14, 0, 0) do
        monday_previous_week = Date.new(2026, 4, 13)

        [0, 1, 2, 3, 4].each do |offset|
          project = create(:project, client: create(:client, company:))
          create(
            :timesheet_entry,
            user:,
            project:,
            duration: 540,
            work_date: monday_previous_week + offset.days
          )
        end

        service.check_entries_and_send_mail(user, company, notification_preference)
      end

      expect(service).not_to have_received(:send_mail)
    end

    it "sends reminder when previous week total is below the expected weekly hours" do
      travel_to Time.zone.local(2026, 4, 6, 14, 0, 0) do
        monday_previous_week = Date.new(2026, 3, 30)

        [0, 1, 2].each do |offset|
          project = create(:project, client: create(:client, company:))
          create(
            :timesheet_entry,
            user:,
            project:,
            duration: 480,
            work_date: monday_previous_week + offset.days
          )
        end

        service.check_entries_and_send_mail(user, company, notification_preference)
      end

      expect(service).to have_received(:send_mail).once
    end

    it "ignores time off from other workspaces when checking weekly totals" do
      travel_to Time.zone.local(2026, 4, 6, 14, 0, 0) do
        other_company = create(:company)
        other_leave = create(:leave, company: other_company, year: 2026)
        other_leave_type = create(:leave_type, leave: other_leave)

        create(
          :timeoff_entry,
          user:,
          leave_type: other_leave_type,
          duration: 2400,
          leave_date: Date.new(2026, 3, 30)
        )

        service.check_entries_and_send_mail(user, company, notification_preference)
      end

      expect(service).to have_received(:send_mail).once
    end

    it "sends at most one reminder per user/company for a given week" do
      travel_to Time.zone.local(2026, 4, 6, 14, 0, 0) do
        monday_previous_week = Date.new(2026, 3, 30)

        [0, 1, 2].each do |offset|
          project = create(:project, client: create(:client, company:))
          create(
            :timesheet_entry,
            user:,
            project:,
            duration: 480,
            work_date: monday_previous_week + offset.days
          )
        end

        2.times do
          service.check_entries_and_send_mail(user, company, notification_preference)
        end
      end

      expect(service).to have_received(:send_mail).once
      expect(notification_preference.reload.weekly_reminder_last_sent_for_week_start).to eq(Date.new(2026, 3, 30))
    end

    it "does not send reminder when legacy hourly durations meet weekly target" do
      travel_to Time.zone.local(2026, 4, 6, 14, 0, 0) do
        monday_previous_week = Date.new(2026, 3, 30)

        [0, 1, 2, 3, 4].each do |offset|
          project = create(:project, client: create(:client, company:))
          create(
            :timesheet_entry,
            user:,
            project:,
            duration: 9.0,
            work_date: monday_previous_week + offset.days
          )
        end

        service.check_entries_and_send_mail(user, company, notification_preference)
      end

      expect(service).not_to have_received(:send_mail)
    end

    it "does not send reminder when legacy hourly durations are split across many entries" do
      travel_to Time.zone.local(2026, 4, 6, 14, 0, 0) do
        monday_previous_week = Date.new(2026, 3, 30)
        project = create(:project, client: create(:client, company:))

        10.times do |index|
          create(
            :timesheet_entry,
            user:,
            project:,
            duration: 4.5,
            work_date: monday_previous_week + (index % 5).days
          )
        end

        service.check_entries_and_send_mail(user, company, notification_preference)
      end

      expect(service).not_to have_received(:send_mail)
    end

    it "still sends reminder for minute granularity entries below weekly target" do
      travel_to Time.zone.local(2026, 4, 6, 14, 0, 0) do
        monday_previous_week = Date.new(2026, 3, 30)
        project = create(:project, client: create(:client, company:))

        10.times do |index|
          create(
            :timesheet_entry,
            user:,
            project:,
            duration: 15,
            work_date: monday_previous_week + (index % 5).days
          )
        end

        service.check_entries_and_send_mail(user, company, notification_preference)
      end

      expect(service).to have_received(:send_mail).once
    end

    it "sends reminder when legacy hourly durations are still below weekly target" do
      travel_to Time.zone.local(2026, 4, 6, 14, 0, 0) do
        monday_previous_week = Date.new(2026, 3, 30)

        [0, 1, 2].each do |offset|
          project = create(:project, client: create(:client, company:))
          create(
            :timesheet_entry,
            user:,
            project:,
            duration: 7.5,
            work_date: monday_previous_week + offset.days
          )
        end

        service.check_entries_and_send_mail(user, company, notification_preference)
      end

      expect(service).to have_received(:send_mail).once
    end
  end

  describe "employment dates" do
    let(:company) { create(:company, working_hours: "40") }
    let(:user) { create(:user, current_workspace_id: company.id) }
    let(:previous_monday) { Date.new(2026, 3, 30) }
    let(:previous_sunday) { Date.new(2026, 4, 5) }

    before do
      user.add_role :employee, company
      create(:notification_preference, :all_enabled, user:, company:)
    end

    def reminders_sent
      travel_to(Time.utc(2026, 4, 6, 8, 30)) { described_class.new.process }

      ActiveJob::Base.queue_adapter.enqueued_jobs.count do |job|
        job["arguments"].first == "SendWeeklyReminderToUserMailer"
      end
    end

    it "skips employees who left before the previous week" do
      create(:employment, company:, user:, resigned_at: previous_monday - 1.day)

      expect(reminders_sent).to eq(0)
    end

    it "skips employees who joined after the previous week" do
      create(:employment, company:, user:, joined_at: previous_sunday + 1.day, resigned_at: nil)

      expect(reminders_sent).to eq(0)
    end

    it "reminds employees who left on the first day of the previous week" do
      create(:employment, company:, user:, resigned_at: previous_monday)

      expect(reminders_sent).to eq(1)
    end

    it "reminds employees who joined on the last day of the previous week" do
      create(:employment, company:, user:, joined_at: previous_sunday, resigned_at: nil)

      expect(reminders_sent).to eq(1)
    end

    it "ignores a removed employment when a later one has not started" do
      create(:employment, company:, user:, resigned_at: nil).discard!
      NotificationPreference.find_by(user:, company:).resubscribe!
      create(:employment, company:, user:, joined_at: previous_sunday + 1.day, resigned_at: nil)

      expect(reminders_sent).to eq(0)
    end

    it "ignores employment in another company" do
      create(:employment, company:, user:, resigned_at: previous_monday - 1.day)
      create(:employment, user:, resigned_at: nil)

      expect(reminders_sent).to eq(0)
    end

    it "reminds employees without recorded employment dates" do
      create(:employment, company:, user:, joined_at: nil, resigned_at: nil)

      expect(reminders_sent).to eq(1)
    end
  end

  describe "#previous_week_date_range" do
    it "derives the previous-week window from the company's timezone" do
      service = described_class.new
      utc_company = create(:company, timezone: "UTC")
      kolkata_company = create(:company, timezone: "Asia/Kolkata")

      # 2026-07-05 20:00 UTC (Sunday) is already Monday 2026-07-06 in Asia/Kolkata
      travel_to(Time.utc(2026, 7, 5, 20, 0, 0)) do
        utc_today = ActiveSupport::TimeZone["UTC"].today
        kolkata_today = ActiveSupport::TimeZone["Asia/Kolkata"].today
        expect(kolkata_today).to eq(utc_today + 1)

        utc_range = service.send(:previous_week_date_range, utc_company)
        kolkata_range = service.send(:previous_week_date_range, kolkata_company)

        expect(utc_range).to eq([utc_today.prev_week.beginning_of_week, utc_today.prev_week.end_of_week])
        expect(kolkata_range).to eq([kolkata_today.prev_week.beginning_of_week, kolkata_today.prev_week.end_of_week])
        expect(kolkata_range).not_to eq(utc_range)
      end
    end
  end
end
