require_relative "agent"
require_relative "router"
require_relative "intents"
require_relative "modules"

# Riceve un comando (scritto o, in futuro, trascritto dalla voce) e lo esegue:
#   1. comandi musicali semplici → subito, senza modello (contesto personale);
#   2. comandi riconosciuti da un modulo acceso (JARVIS_MODULES) → subito, sempre nel contesto personale;
#   3. altrimenti il router sceglie il contesto e risponde l'agente di quel contesto.
class Dispatcher
  Reply = Struct.new(:label, :text, :links)

  def initialize(forced: nil, agent_factory: nil, music: Music, modules: Modules.none)
    @forced = forced && Contexts.fetch(forced).id
    @modules = modules
    @agent_factory = agent_factory || ->(context) { Agent.new(context, modules: @modules) }
    @music = music
    @agents = {}
  end

  def handle(text)
    # Un comando con parole di lavoro non è mai un comando musicale rapido.
    if @forced != :work && Router.hits(text, Router::WORK_WORDS).zero? && (intent = Intents.music(text))
      action, app = intent
      return Reply.new("personale · comando rapido", @music.control(action, nil, app: app))
    end

    # I moduli (dispensa, …) sono personali: mai con parole o prefisso di lavoro.
    # Chi dice "personale" vuole restare dentro: i moduli rispondono solo ai comandi certi.
    said_personal = text.to_s.match?(/\A\s*personale?\b/i)
    if personal_command?(text) && (name, reply = @modules.handle(text.to_s.sub(/\A\s*(personale|personal)\s*[:,]\s*/i, ""), strict: said_personal))
      return Reply.new("personale · #{name}", reply.text, reply.links)
    end

    route = @forced ? Router::Route.new(@forced, text, "scelto") : Router.route(text)

    agent = @agents[route.context] ||= @agent_factory.call(Contexts.fetch(route.context))
    Reply.new("#{agent.context.label} · #{route.reason}", agent.ask(route.text))
  end

  private

  def personal_command?(text)
    return false if @forced == :work || text.to_s.match?(/\A\s*(lavoro|work)\s*[:,]/i)

    @forced == :personal || Router.hits(text, Router::WORK_WORDS).zero?
  end
end
