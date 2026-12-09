# frozen_string_literal: true

require "rails_helper"

RSpec.describe EmployeeRecordPolicy do
  let(:company) { create(:company) }
  let(:user) { create(:user, current_workspace: company) }
  let!(:employment) { create(:employment, company:, user:, joined_at: nil, resigned_at: nil) }
  let(:policy) { described_class.new(user, EmployeeRecord) }
  let(:workspace_today) { company.resolved_time_zone.today }

  before { user.add_role(:employee, company) }

  it "allows each kept staff role with an unknown start and native payroll disabled" do
    allow(Payroll::Entitlement).to receive(:enabled?).and_return(false)
    described_class::STAFF_ROLES.each do |role|
      user.roles.clear
      user.add_role(role, company)
      expect(policy.index?).to be(true), role
    end
  end

  it "rejects future actors and former, discarded, client and foreign-workspace actors and targets" do
    target = create(:user, current_workspace: company)
    target.add_role(:employee, company)
    target_employment = create(:employment, company:, user: target, joined_at: nil, resigned_at: nil)
    user.add_role(:admin, company)
    target_policy = described_class.new(user, target_employment)
    expect(target_policy.show?).to be(true)
    [[user, employment], [target, target_employment]].each do |member, membership|
      changes = [{ resigned_at: workspace_today.prev_day }, { discarded_at: Time.current }]
      changes.unshift({ joined_at: workspace_today.next_day }) if member == user
      changes.each do |attributes|
        membership.update_columns(attributes)
        expect(target_policy.show?).to be(false), attributes.inspect
        membership.update_columns(joined_at: nil, resigned_at: nil, discarded_at: nil)
      end
      member.update_column(:discarded_at, Time.current)
      expect(target_policy.show?).to be(false)
      member.update_column(:discarded_at, nil)
      roles = member.roles.to_a
      member.roles.clear
      member.add_role(:client, company)
      expect(target_policy.show?).to be(false)
      member.roles = roles
    end
    employment.update_column(:company_id, create(:company).id)
    expect(policy.index?).to be(false)
    expect(target_policy.show?).to be(false)
  end

  it "keeps today's resignation active and never grants coworkers access to one another" do
    employment.update_column(:resigned_at, workspace_today)
    expect(policy.index?).to be(true)
    coworker = create(:user, current_workspace: company)
    coworker.add_role(:employee, company)
    other = create(:employment, company:, user: coworker, joined_at: nil, resigned_at: nil)
    expect(described_class.new(user, other).show?).to be(false)
  end

  it "lets an active Admin prepare a future staff record without granting that future member access" do
    user.add_role(:admin, company)
    future = create(:user, current_workspace: company)
    membership = create(:employment, company:, user: future, joined_at: workspace_today.next_day, resigned_at: nil)
    future.add_role(:employee, company)
    expect(described_class.new(user, membership).show?).to be(true)
    expect(described_class.new(user, membership).update?).to be(true)
    expect(described_class.new(future, membership).index?).to be(false)
    expect(described_class.new(future, membership).show?).to be(false)
  end

  [
    ["Asia/Kolkata", Time.utc(2026, 11, 15, 20), :joined_at, Date.new(2026, 11, 16), true],
    ["Asia/Kolkata", Time.utc(2026, 11, 15, 20), :resigned_at, Date.new(2026, 11, 15), false],
    ["America/Los_Angeles", Time.utc(2026, 11, 16, 2), :joined_at, Date.new(2026, 11, 16), false],
    ["America/Los_Angeles", Time.utc(2026, 11, 16, 2), :resigned_at, Date.new(2026, 11, 15), true]
  ].each do |zone, now, field, date, allowed|
    it "#{allowed ? 'allows' : 'denies'} access for #{field}=#{date} using the #{zone} employment day" do
      Time.use_zone("UTC") do
        travel_to(now) do
          company.update!(timezone: zone)
          employment.update_column(field, date)

          expect(policy.index?).to be(allowed)
        end
      end
    end
  end

  [
    ["Asia/Kolkata", Time.utc(2026, 11, 15, 20), false],
    ["America/Los_Angeles", Time.utc(2026, 11, 16, 2), true]
  ].each do |zone, now, allowed|
    it "#{allowed ? 'allows' : 'denies'} Admin access to a departing employee using the #{zone} employment day" do
      Time.use_zone("UTC") do
        travel_to(now) do
          company.update!(timezone: zone)
          user.add_role(:admin, company)
          target = create(:user, current_workspace: company)
          target.add_role(:employee, company)
          membership = create(:employment, company:, user: target, joined_at: Date.new(2020, 1, 1), resigned_at: Date.new(2026, 11, 15))

          expect(described_class.new(user, membership).show?).to be(allowed)
        end
      end
    end
  end

  it "denies access without an active workspace" do
    user.update!(current_workspace: nil)

    expect(policy.index?).to be(false)
  end

  it "uses the selected workspace's time zone even when the previous workspace was cached" do
    Time.use_zone("UTC") do
      travel_to(Time.utc(2026, 11, 15, 20)) do
        company.update!(timezone: "America/Los_Angeles")
        expect(user.current_workspace.id).to eq(company.id)
        selected = create(:company, timezone: "Asia/Kolkata")
        create(:employment, company: selected, user:, joined_at: Date.new(2026, 11, 16), resigned_at: nil)
        user.add_role(:employee, selected)
        user.update!(current_workspace: selected)

        expect(policy.index?).to be(true)
      end
    end
  end
end
