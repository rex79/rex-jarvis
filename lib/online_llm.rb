require_relative "config"
require_relative "openrouter"
require_relative "claude_cli"

# Il modello online per contenuti pubblici e ricette, secondo JARVIS_DIGEST_PROVIDER.
module OnlineLLM
  # openrouter_model: il modello di OpenRouter; con Claude è la riserva, se c'è anche la chiave.
  def self.build(openrouter_model)
    return OpenRouter.new(model: openrouter_model) unless Config::DIGEST_PROVIDER == "claude"

    reserve = !openrouter_model.to_s.empty? && !ENV["OPENROUTER_API_KEY"].to_s.empty?
    reserve ? WithReserve.new(ClaudeCli.new, OpenRouter.new(model: openrouter_model)) : ClaudeCli.new
  end

  # Prova il primo; se non risponde passa alla riserva e ci resta per un po', così un digest con i
  # limiti del piano esauriti non perde tempo a ogni voce.
  class WithReserve
    PAUSE = 15 * 60

    def initialize(main, reserve, clock: -> { Time.now })
      @main = main
      @reserve = reserve
      @clock = clock
      @last = main
    end

    def model = @last.model
    def provider = @last.provider

    def chat(messages, **options)
      if @paused_until.nil? || @clock.call >= @paused_until
        begin
          answer = @main.chat(messages, **options)
          @last = @main
          return answer
        rescue StandardError => e
          warn "⚠️  #{e.message}: uso la riserva (#{@reserve.provider})"
          @paused_until = @clock.call + PAUSE
        end
      end
      answer = @reserve.chat(messages, **options)
      @last = @reserve
      answer
    end
  end
end
