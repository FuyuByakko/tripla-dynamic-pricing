require "test_helper"

class RateCatalogTest < ActiveSupport::TestCase
  test "includes every period, hotel and room combination" do
    RateCatalog::PERIODS.each do |period|
      RateCatalog::HOTELS.each do |hotel|
        RateCatalog::ROOMS.each do |room|
          assert_includes RateCatalog.all_combinations, { period:, hotel:, room: }
        end
      end
    end
  end

  test "has the 36 combinations the design is based on" do
    assert_equal 36, RateCatalog.all_combinations.size
  end

  test "contains each combination only once" do
    combinations = RateCatalog.all_combinations

    assert_equal combinations.uniq.size, combinations.size
  end

  test "sets the keys the model expects in its attributes list" do
    RateCatalog.all_combinations.each do |combination|
      assert_equal %i[period hotel room], combination.keys
    end
  end
end
