class Api::V1::PricingController < ApplicationController
  # Tells clients to retry after 20s after a 503.
  # Refresh retries start within seconds, so a short wait is usually enough.
  RETRY_AFTER_SECONDS = 20

  before_action :validate_params

  def index
    period = params[:period]
    hotel  = params[:hotel]
    room   = params[:room]

    service = Api::V1::PricingService.new(period:, hotel:, room:)
    service.run
    if service.valid?
      render json: { rate: service.result }
    else
      # Respond with a 503 as service unavailable and a user/client aimed service error message
      response.set_header("Retry-After", RETRY_AFTER_SECONDS.to_s)
      render json: { error: service.errors.join(", ") }, status: :service_unavailable
    end
  end

  private

  def validate_params
    # Validate required parameters
    unless params[:period].present? && params[:hotel].present? && params[:room].present?
      return render json: { error: "Missing required parameters: period, hotel, room" }, status: :bad_request
    end

    # Validate parameter values. Only exact option values pass, so nothing a client writes ever reaches Redis keys or the external rate api.
    unless PricingOptions::PERIODS.include?(params[:period])
      return render json: { error: "Invalid period. Must be one of: #{PricingOptions::PERIODS.join(', ')}" }, status: :bad_request
    end

    unless PricingOptions::HOTELS.include?(params[:hotel])
      return render json: { error: "Invalid hotel. Must be one of: #{PricingOptions::HOTELS.join(', ')}" }, status: :bad_request
    end

    unless PricingOptions::ROOMS.include?(params[:room])
      return render json: { error: "Invalid room. Must be one of: #{PricingOptions::ROOMS.join(', ')}" }, status: :bad_request
    end
  end
end
