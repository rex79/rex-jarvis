require "json"
require "open3"
require "tmpdir"
require "timeout"
require_relative "config"

# Claude con l'abbonamento dell'utente, attraverso Claude Code installato sulla macchina (`claude -p`).
# Stessa forma di OpenRouter#chat, così digest e dispensa non cambiano.
#   - Solo testo in ingresso e in uscita: nessuno strumento, MCP, hook o impostazione personale, in una
#     cartella vuota. Il digest contiene testo preso da internet: non deve poter far fare nulla.
#   - Il processo riceve un ambiente minimo: non vede le altre chiavi di ~/.jarvis_env e nemmeno
#     ANTHROPIC_API_KEY, che farebbe pagare a consumo invece di usare l'abbonamento.
#   - Mai per il contesto di lavoro né per le note: quelli restano su Ollama locale.
class ClaudeCli
  # Accesso scaduto o limiti del piano raggiunti: inutile riprovare subito.
  class AuthError < StandardError; end

  TIMEOUT = 120
  PASSED_ENV = %w[HOME USER LOGNAME LANG LC_ALL TMPDIR CLAUDE_CODE_OAUTH_TOKEN CLAUDE_CONFIG_DIR].freeze
  STOP = /log ?in|authenticat|oauth|credential|\b40[13]\b|limit/i

  attr_reader :model

  # Il servizio systemd e il cron hanno un PATH ridotto: ~/.local/bin va cercato esplicitamente.
  def self.find_bin
    return File.expand_path(ENV["JARVIS_CLAUDE_BIN"]) unless ENV["JARVIS_CLAUDE_BIN"].to_s.empty?

    dirs = ["#{Dir.home}/.local/bin"] + ENV["PATH"].to_s.split(File::PATH_SEPARATOR)
    dirs.map { |dir| File.join(dir, "claude") }.find { |path| File.file?(path) && File.executable?(path) }
  end

  def initialize(model: Config::CLAUDE_MODEL, bin: self.class.find_bin, timeout: TIMEOUT)
    @model = model
    @bin = bin
    @timeout = timeout
  end

  def provider = "claude"

  # options (temperatura, lunghezza) non esistono in `claude -p`: la lunghezza la chiede il prompt.
  def chat(messages, options: nil, **)
    raise AuthError, "Claude Code non trovato: installalo o imposta JARVIS_CLAUDE_BIN" unless @bin && File.executable?(@bin)

    system, rest = messages.partition { |m| m[:role].to_s == "system" }
    started = Time.now
    out, ok = run(system.map { |m| m[:content] }.join("\n\n"), rest.map { |m| m[:content] }.join("\n\n"))
    content = parse(out, ok)
    puts "[CLAUDE] #{@model} ha risposto in #{(Time.now - started).round(1)}s"
    { "message" => { "role" => "assistant", "content" => content } }
  end

  private

  def run(system, prompt)
    env = ENV.to_h.slice(*PASSED_ENV).merge("PATH" => "#{File.dirname(@bin)}:/usr/local/bin:/usr/bin:/bin")
    command = [@bin, "-p", "--output-format", "json", "--model", @model, "--system-prompt", system,
               "--tools", "", "--safe-mode", "--strict-mcp-config", "--no-session-persistence"]
    Dir.mktmpdir("jarvis-claude") do |dir|
      Open3.popen2(env, *command, chdir: dir, err: File::NULL, unsetenv_others: true, pgroup: true) do |stdin, stdout, wait|
        Timeout.timeout(@timeout) do
          begin
            stdin.write(prompt)
          rescue Errno::EPIPE
            nil # uscito prima di leggere: il motivo è nella risposta
          end
          stdin.close
          [stdout.read.to_s.dup.force_encoding(Encoding::UTF_8).scrub, wait.value.success?]
        end
      rescue Timeout::Error
        begin
          Process.kill("KILL", -wait.pid)
        rescue Errno::ESRCH
          nil
        end
        raise "Claude non ha risposto entro #{@timeout} secondi"
      end
    end
  end

  def parse(out, success)
    data = JSON.parse(out)
    text = data["result"].to_s.strip
    if !success || data["is_error"]
      message = "Claude: #{text.empty? ? data['subtype'] || 'errore' : text[0, 200]}"
      raise(text.match?(STOP) ? AuthError : RuntimeError, message)
    end
    raise "Claude ha dato una risposta vuota" if text.empty?

    text
  rescue JSON::ParserError
    raise "Claude ha dato una risposta non leggibile (prova: claude -p \"ciao\")"
  end
end
