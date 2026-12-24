require "minitest/autorun"
require "tmpdir"
require "json"
require_relative "../lib/online_llm"

class ClaudeCliTest < Minitest::Test
  MESSAGES = [{ role: "system", content: "Regole" }, { role: "user", content: "Perché è così?" }].freeze

  # Un finto `claude` che registra argomenti, ambiente e testo ricevuto.
  def with_claude(body)
    Dir.mktmpdir do |dir|
      bin = File.join(dir, "claude")
      File.write(bin, "#!/bin/sh\nprintf '%s\\n' \"$@\" > '#{dir}/args'\nenv > '#{dir}/env'\nls -A > '#{dir}/ls'\ncat > '#{dir}/in'\n#{body}\n")
      File.chmod(0o755, bin)
      yield bin, dir
    end
  end

  def reply(data) = "cat <<'J'\n#{JSON.generate(data)}\nJ"
  def quiet(&) = capture_io(&)

  def with_env(vars)
    old = vars.keys.to_h { |k| [k, ENV[k]] }
    vars.each { |k, v| ENV[k] = v }
    yield
  ensure
    old.each { |k, v| ENV[k] = v }
  end

  def test_chat_is_text_only_and_hides_other_keys
    with_env("OPENROUTER_API_KEY" => "sk-or", "ANTHROPIC_API_KEY" => "sk-ant", "CLAUDE_CODE_OAUTH_TOKEN" => "abbonamento") do
      with_claude(reply(result: "Perché sì.", is_error: false)) do |bin, dir|
        out = nil
        quiet { out = ClaudeCli.new(model: "haiku", bin: bin).chat(MESSAGES, options: { num_predict: 5 }) }
        assert_equal "Perché sì.", out["message"]["content"]
        assert_equal "Perché è così?", File.read("#{dir}/in", encoding: "UTF-8")
        args = File.read("#{dir}/args", encoding: "UTF-8")
        assert_includes args, "--tools\n\n"
        %w[--safe-mode --strict-mcp-config --no-session-persistence].each { |flag| assert_includes args, flag }
        assert_includes args, "--system-prompt\nRegole"
        env = File.read("#{dir}/env", encoding: "UTF-8")
        assert_includes env, "CLAUDE_CODE_OAUTH_TOKEN=abbonamento"
        refute_match(/sk-or|sk-ant/, env)
        assert_empty File.read("#{dir}/ls")
      end
    end
  end

  def test_expired_login_and_limits_are_auth_errors
    ["Not logged in · Please run /login", "You've hit your session limit"].each do |text|
      with_claude("#{reply(result: text, is_error: true)}\nexit 1") do |bin, _|
        error = assert_raises(ClaudeCli::AuthError) { ClaudeCli.new(bin: bin).chat(MESSAGES) }
        assert_includes error.message, text
      end
    end
  end

  def test_other_failures_are_readable
    with_claude("echo boh") { |bin, _| assert_match(/non leggibile/, assert_raises(RuntimeError) { ClaudeCli.new(bin: bin).chat(MESSAGES) }.message) }
    with_claude("sleep 20") do |bin, _|
      started = Time.now
      assert_match(/entro 1 secondi/, assert_raises(RuntimeError) { ClaudeCli.new(bin: bin, timeout: 1).chat(MESSAGES) }.message)
      assert_operator Time.now - started, :<, 10
    end
    assert_raises(ClaudeCli::AuthError) { ClaudeCli.new(bin: nil).chat(MESSAGES) }
  end
end

class WithReserveTest < Minitest::Test
  class Fake
    attr_reader :calls, :provider
    attr_accessor :broken

    def initialize(provider) = (@provider = provider; @calls = 0)
    def model = "m-#{provider}"

    def chat(_messages, **)
      @calls += 1
      raise ClaudeCli::AuthError, "limite" if broken

      { "message" => { "content" => provider } }
    end
  end

  def test_uses_reserve_for_a_while_then_retries
    now = Time.at(0)
    main = Fake.new("claude")
    reserve = Fake.new("openrouter")
    llm = OnlineLLM::WithReserve.new(main, reserve, clock: -> { now })
    main.broken = true
    capture_io { 2.times { assert_equal "openrouter", llm.chat([])["message"]["content"] } }
    assert_equal 1, main.calls
    assert_equal "openrouter", llm.provider

    main.broken = false
    now += OnlineLLM::WithReserve::PAUSE
    assert_equal "claude", llm.chat([])["message"]["content"]
    assert_equal "m-claude", llm.model
  end
end
