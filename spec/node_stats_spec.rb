require_relative 'spec_helper'

describe Oxidized::Node::Stats do
  before(:each) do
    Oxidized.asetus = Asetus.new
  end

  it "records the current time as mtime by default" do
    stats = Oxidized::Node::Stats.new
    stats.update_mtime
    _(stats.mtime).must_be_instance_of Time
  end

  it "records a given time as mtime" do
    time = Time.utc(2026, 1, 2, 3, 4, 5)
    stats = Oxidized::Node::Stats.new
    stats.update_mtime(time)
    _(stats.mtime).must_equal time
  end
end
