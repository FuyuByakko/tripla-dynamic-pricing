# The parameter values supported by the pricing model.
# Shared by request validation (controller) and the batch refresher.
module PricingOptions
  # Setup the supported options for each possible input
  PERIODS = %w[Summer Autumn Winter Spring].freeze
  HOTELS = %w[FloatingPointResort GitawayHotel RecursionRetreat].freeze
  ROOMS = %w[SingletonRoom BooleanTwin RestfulKing].freeze

  # All 36 combinations, as hashes ready for the model's `attributes` list.
  def self.all_combinations
    PERIODS.product(HOTELS, ROOMS).map { |period, hotel, room| { period:, hotel:, room: } }
  end
end
