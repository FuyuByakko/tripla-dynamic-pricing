require "test_helper"

class PricingOptionsTest < ActiveSupport::TestCase
  test "includes every period, hotel and room combination" do
    PricingOptions::PERIODS.each do |period|
      PricingOptions::HOTELS.each do |hotel|
        PricingOptions::ROOMS.each do |room|
          assert_includes PricingOptions.all_combinations, { period:, hotel:, room: }
        end
      end
    end
  end

  test "has the 36 combinations the design is based on" do
    assert_equal 36, PricingOptions.all_combinations.size
  end

  test "contains each combination only once" do
    combinations = PricingOptions.all_combinations

    assert_equal combinations.uniq.size, combinations.size
  end

  test "sets the keys the model expects in its attributes list" do
    PricingOptions.all_combinations.each do |combination|
      assert_equal %i[period hotel room], combination.keys
    end
  end
end
