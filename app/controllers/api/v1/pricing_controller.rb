class Api::V1::PricingController < ApplicationController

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
      render json: { error: service.errors.join(', ') }, status: :bad_request
    end
  end

  private

  def validate_params
    # Validate required parameters
    unless params[:period].present? && params[:hotel].present? && params[:room].present?
      return render json: { error: "Missing required parameters: period, hotel, room" }, status: :bad_request
    end
    
    # Validate parameter values. Only exact catalog values pass, so nothing a client writes ever reaches Redis keys or the model.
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
