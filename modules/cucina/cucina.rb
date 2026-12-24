require "json"
require "fileutils"
require "securerandom"
require_relative "../../lib/config"
require_relative "../../lib/modules"
require_relative "../dispensa/dispensa" # alimenti: stesso modo di riconoscerli (caricarla non la accende)

# Timer e lista della spesa per la dashboard in cucina. Tutto con regole fisse: nessun modello, nulla
# esce dal computer.
#   - I timer stanno sul Mac mini (~/.jarvis/cucina_timer.json, l'ora di fine): se il tablet si ricarica o
#     la dashboard riparte non si perdono. A suonare è la pagina aperta, che conta da sola fino a zero.
#   - La lista della spesa è una nota, ~/brain/casa/spesa.md, correggibile a mano.
#   - Con il modulo dispensa acceso: "ho finito i piselli" fa proporre l'aggiunta alla lista, e quello che
#     si è comprato passa dalla lista a frigo, congelatore o dispensa.
module Cucina
  # Durate dette o scritte: "9 minuti", "un quarto d'ora", "un'ora e mezza", "due minuti e mezzo".
  module Duration
    MAX = 24 * 3600
    UNITS = %w[zero uno due tre quattro cinque sei sette otto nove dieci undici dodici tredici quattordici quindici
               sedici diciassette diciotto diciannove].freeze
    TENS = %w[venti trenta quaranta cinquanta sessanta settanta ottanta novanta].freeze
    NUMBERS = UNITS.each_with_index.to_h.merge(
      TENS.each_with_index.flat_map do |ten, i|
        value = (i + 2) * 10
        [[ten, value]] + (1..9).map { |n| [([1, 8].include?(n) ? ten[0..-2] : ten) + UNITS[n], value + n] }
      end.to_h
    ).merge("ventitré" => 23, "trentatré" => 33, "quarantatré" => 43, "cento" => 100).freeze
    WORD = /\b(#{NUMBERS.keys.sort_by { |w| -w.length }.join('|')})\b/
    HOUR = /or[ae]|h/
    MINUTE = /minut[oi]|min/
    SECOND = /second[oi]|sec/

    # Restituisce [secondi, testo senza la durata (al suo posto "|")]; secondi è nil se non c'è una durata.
    def self.extract(clean)
      text = clean.tr(",;", "  ").gsub(WORD) { NUMBERS[Regexp.last_match(1)].to_s }
                  .gsub(/(\d)(?=(?:h|min|sec)\b)/, '\1 ')
                  .gsub(/\b(?:un|una)\b(?= (?:#{HOUR}|#{MINUTE}|#{SECOND}|quarto)\b)/, "1").squeeze(" ")
      total = 0
      found = false
      take = lambda do |pattern, &value|
        text = text.gsub(pattern) { total += value.call(Regexp.last_match); found = true; "|" }
      end
      take.call(/\b(\d+) quart[oi] d ora\b/) { |m| m[1].to_i * 900 }
      take.call(/\b(?:mezz ora|mezzora|mezza ora)\b/) { 1800 }
      take.call(/\b(\d+) (?:#{HOUR})\b(?: e (?:(mezz[ao])|(1 quarto)|(\d+)(?! (?:#{MINUTE}|#{SECOND})\b))\b)?/) do |m|
        (m[1].to_i * 3600) + (m[2] ? 1800 : 0) + (m[3] ? 900 : 0) + (m[4].to_i * 60)
      end
      take.call(/\b(\d+) (?:#{MINUTE})\b(?: e (?:(mezz[ao])|(\d+)(?! (?:#{SECOND})\b))\b)?/) do |m|
        (m[1].to_i * 60) + (m[2] ? 30 : 0) + m[3].to_i
      end
      take.call(/\b(\d+) (?:#{SECOND})\b/) { |m| m[1].to_i }
      [found ? total : nil, text]
    end

    # "3 minuti e 20 secondi": così si legge anche ad alta voce.
    def self.say(seconds)
      hours, rest = seconds.to_i.divmod(3600)
      minutes, secs = rest.divmod(60)
      parts = [[hours, "ora", "ore"], [minutes, "minuto", "minuti"], [secs, "secondo", "secondi"]]
              .reject { |n, *| n.zero? }.map { |n, one, many| n == 1 ? "#{one == 'ora' ? "un'" : 'un '}#{one}" : "#{n} #{many}" }
      parts.empty? ? "meno di un secondo" : Dispensa.sentence(parts)
    end
  end

  # Un file riscritto per intero, sotto un lock: dashboard, voce e terminale possono sovrapporsi.
  module LockedFile
    def change
      FileUtils.mkdir_p(File.dirname(@path))
      File.open("#{@path}.lock", File::RDWR | File::CREAT, 0o600) do |lock|
        lock.flock(File::LOCK_EX)
        data = all
        result = yield data
        File.write("#{@path}.tmp", render(data), perm: 0o600)
        File.rename("#{@path}.tmp", @path)
        result
      end
    end
  end

  class Timers
    include LockedFile

    MAX = 10
    KEEP = 30 * 60 # un timer scaduto e mai fermato sparisce dopo mezz'ora

    Timer = Struct.new(:id, :name, :ends_at, :total) do
      def remaining(now) = (ends_at - now.to_f).ceil
    end

    def initialize(path = File.expand_path("~/.jarvis/cucina_timer.json"), clock: -> { Time.now })
      @path = path
      @clock = clock
    end

    def now = @clock.call

    def all
      return [] unless File.file?(@path)

      JSON.parse(File.read(@path, encoding: "UTF-8"))
          .map { |t| Timer.new(t["id"].to_s, t["name"].to_s, Float(t["ends_at"]), t["total"].to_i) }
          .select { |t| t.remaining(now) > -KEEP }.sort_by(&:ends_at)
    rescue JSON::ParserError, TypeError, ArgumentError, NoMethodError
      [] # file rovinato: si riparte senza timer
    end

    def start(seconds, name)
      raise ArgumentError, "la durata deve essere tra un secondo e 24 ore" unless seconds.between?(1, Duration::MAX)

      change do |timers|
        raise ArgumentError, "ci sono già #{MAX} timer: fermane uno" if timers.size >= MAX

        Timer.new(SecureRandom.hex(4), name.to_s.strip[0, 40], now.to_f + seconds, seconds).tap { |timer| timers << timer }
      end
    end

    def stop(ids) = change { |timers| timers.reject! { |t| ids.include?(t.id) } }

    # Un timer già scaduto riparte da adesso; uno in corso si allunga.
    def extend(id, seconds)
      raise ArgumentError, "durata non valida" unless seconds.between?(1, Duration::MAX)

      change do |timers|
        timer = timers.find { |t| t.id == id } or raise ArgumentError, "timer non trovato"
        late = timer.remaining(now) <= 0
        timer.total = late ? seconds : timer.total + seconds
        timer.ends_at = [timer.ends_at, now.to_f].max + seconds
        timer
      end
    end

    private

    def render(timers) = JSON.generate(timers.map(&:to_h))
  end

  class Shopping
    include LockedFile

    MAX = 100

    def initialize(path = File.join(Config::BRAIN_DIR, "casa", "spesa.md"))
      @path = path
    end

    def all
      return [] unless File.file?(@path)

      File.read(@path, encoding: "UTF-8").scrub.lines.filter_map { |line| line[/\A[-*]\s+(.+?)\s*\z/, 1] }
    end

    # Una voce già presente viene aggiornata invece di raddoppiare.
    def add(names)
      change do |items|
        names.each { |name| items.reject! { |item| Dispensa.key(item) == Dispensa.key(name) } }
        raise ArgumentError, "la lista della spesa è piena" if items.size + names.size > MAX

        items.concat(names)
        names
      end
    end

    # Restituisce [voci tolte, richieste non trovate].
    def remove(queries)
      change do |items|
        missing = []
        removed = queries.flat_map do |query|
          hits = find(items, query)
          missing << query if hits.empty?
          items.reject! { |item| hits.include?(item) }
          hits
        end
        [removed, missing]
      end
    end

    # Toglie la voce con esattamente quel nome (il tocco sulla dashboard).
    def delete(name) = change { |items| items.delete(name) }
    def clear = change(&:clear)

    def find(items, query)
      wanted = Dispensa.key(query)
      wanted.empty? ? [] : items.select { |item| (wanted - Dispensa.key(item)).empty? }
    end

    private

    def render(items)
      ["# Lista della spesa", "", "Tenuta da Jarvis (modulo cucina). Puoi correggere le righe a mano.", "",
       *items.map { |item| "- #{item}" }, ""].join("\n")
    end
  end

  # Capisce le frasi. Restituisce [azione, argomenti…] oppure nil se la frase non lo riguarda.
  module Commands
    TIMER = /\b(?:timer|taimer|tymer|conto alla rovescia)\b/
    REMIND = /\A(?:avvisami|avvertimi|ricordami|chiamami)\b.*\b(?:tra|fra)\b|\A(?:tra|fra)\b.*\b(?:avvisami|avvertimi|ricordami|chiamami)\b/
    STOP = /\b(?:chiudi|ferma\w*|spegni\w*|annulla\w*|cancella\w*|togli\w*|elimina\w*|basta|stop|disattiva\w*|interrompi\w*)\b/
    HUSH = /\A(?:ferma\w*|spegni\w*|stop|basta|silenzio|ok|fatto)\z/ # solo mentre un timer suona
    LEFT = /\b(?:quanto (?:manca|tempo)|a che punto|quali|che|quanti|elenc\w*|mostra\w*|dimmi)\b/
    MORE = /\b(?:allunga\w*|prolunga\w*|altri|altre|altro)\b|\baggiungi\b/
    NEW = /\b(?:un|1) (?:altro |nuovo )?(?:timer|taimer|tymer)\b/
    ALL = /\btutt[ie]\b/
    # Parole che circondano il nome di un timer, tolte ai bordi: "di 9 minuti per la pasta" → "pasta".
    EDGE = /(?:jarvis|metti\w*|imposta\w*|fai|fa|fammi|avvia\w*|attiva\w*|aggiungi\w*|crea\w*|parti|partire|punta\w*|avvisami|avvertimi|ricordami|chiamami|
            un|uno|una|1|il|lo|la|i|gli|le|l|di|d|del|dello|della|dei|degli|delle|dell|per|da|a|al|allo|alla|ai|agli|alle|all|su|sul|sulla|in|con|che|
            e|ed|tra|fra|nuovo|altro|altri|chiamato|ok|per\ favore|grazie|adesso|ora|quando|quanto|manca|tempo|minuti|dimmi)/x
    LIST_NAME = /(?:(?:al|n?el|dal|sul|del)?la\s+)?lista(?:\s+(?:della|per la|di))?\s+spesa|(?:alla|nella|dalla|sulla|della|la)\s+spesa|(?:alla|nella|dalla|sulla)\s+lista(?!\s+d)/
    SHOP = /\b(?:#{LIST_NAME})\b/
    BUY = /\A(?:(?:mi |ci )?(?:devo|dobbiamo|bisogna|ricordami di|ricordati di)\s+(?:comprare|prendere al supermercato)|compra)\b/
    ADD = /\A(?:aggiungi|aggiungere|metti|mettere|inserisci|segna|scrivi)\b/
    REMOVE = /\A(?:togli|togliere|rimuovi|elimina|cancella|leva)\b/
    CLEAR = /\bsvuota\w*\b|\A(?:cancella|elimina) (?:tutta )?(?:la )?lista\b|\A(?:ho|abbiamo) fatto la spesa\z/
    BOUGHT = /\A(?:ho|abbiamo) (?:comprato|preso)\b/
    WHAT_TO_BUY = /\b(?:cosa|cos|che) (?:cosa )?(?:devo|dobbiamo|c è da|bisogna) (?:comprare|prendere)\b/
    SHOW = /\b(?:cosa|cos|che|leggi\w*|mostra\w*|elenca\w*|dimmi|qual)\b/
    FINISHED = /\A(?:(?:ho|abbiamo) finito|è finit[oa]|sono finit[ei])\b/
    EXTRA = /(?:\s(?:grazie|per favore|pure|jarvis|dai|aggiungi\w*|svuota\w*|fallo))*/
    YES = /\A(?:sì|si|ok|okay|va bene|certo|volentieri|d accordo|fallo|aggiungi(?:l[oaie])?|svuotala)#{EXTRA}\z/
    NO = /\A(?:no|non serve|lascia stare|lascia perdere|niente)#{EXTRA}\z/

    # Quello che manca di solito in casa e non è già tra i cibi della dispensa: serve a distinguere
    # "ho finito il latte" da "ho finito il libro".
    GROCERIES = (Dispensa::Commands::FOOD_KEYS + %w[
      latte burro olio sale zucchero farina aceto caffè tè tisane acqua vino birra succo yogurt panna prosciutto salame speck
      bresaola mortadella pancetta guanciale wurstel stracchino gorgonzola pecorino grana passata pelati spezie pepe origano
      basilico prezzemolo rosmarino aglio lievito miele nutella cereali fette crackers grissini taralli cracker patatine olive
      capperi acciughe sgombro mais arance mandarini uva kiwi pesche albicocche pompelmo ananas avocado lattuga rucola
      sedano finocchi cetrioli bietole verza porri zenzero noci mandorle nocciole pistacchi surgelati bastoncini
      detersivo ammorbidente candeggina sapone bagnoschiuma shampoo balsamo dentifricio spazzolini deodorante
      carta scottex tovaglioli fazzoletti pellicola alluminio spugne sacchetti pastiglie brillantante pannolini crocchette lettiera
      batterie lampadine
    ].flat_map { |word| Dispensa.key(word) }).uniq.freeze

    def self.normalize(text) = Dispensa::Commands.normalize(text)

    def self.timer_name(rest)
      rest.gsub(TIMER, "|").split("|").map do |part|
        part = part.strip
        nil while part.sub!(/\A#{EDGE}(?=\s|\z)\s*/, "") || part.sub!(/(?:\A|\s+)#{EDGE}\z/, "")
        part
      end.reject(&:empty?).first.to_s
    end

    def self.items(rest) = Dispensa::Commands.items(rest.gsub(SHOP, " "))

    def self.grocery?(name) = (Dispensa.key(name) & GROCERIES).any?
  end

  class Module < Modules::Base
    ASK_FOR = 2 * 60 # per quanto vale un "sì" dopo una domanda

    Question = Struct.new(:id, :kind, :items, :text, :at)

    # pantry: la dispensa, se quel modulo è acceso (nil altrimenti).
    def initialize(timers: Timers.new, shopping: Shopping.new,
                   pantry: Config::MODULES.include?("dispensa") ? Dispensa::Store.new : nil, today: -> { Date.today })
      @timers = timers
      @shopping = shopping
      @pantry = pantry
      @today = today
      @lock = Mutex.new # la domanda in sospeso è letta e scritta da richieste diverse
    end

    def handle(text)
      clean = Commands.normalize(text)
      answer(clean) || timer_command(clean) || shopping_command(clean)
    rescue ArgumentError => e
      "#{e.message[0].upcase}#{e.message[1..]}."
    end

    # Dopo un comando della dispensa: un alimento finito si può segnare da comprare, uno messo via esce dalla lista.
    def after(name, text)
      return nil unless name == "dispensa"

      clean = Commands.normalize(text)
      if clean.match?(Commands::FINISHED)
        propose(Commands.items(clean.sub(Commands::FINISHED, "")))
      elsif clean.match?(Dispensa::Commands::ADD) && Dispensa::Commands.place_of(clean)
        removed, = @shopping.remove(Commands.items(clean.sub(Dispensa::Commands::ADD, "")))
        "Tolto dalla lista della spesa: #{Dispensa.sentence(removed)}." unless removed.empty?
      end
    end

    def tools
      [
        Modules.tool("timer_avvia", "Avvia un timer da cucina",
                     { minuti: { type: "number" }, nome: { type: "string", description: "A cosa serve, es. pasta" } }, ["minuti"]),
        Modules.tool("spesa_aggiungi", "Aggiunge voci alla lista della spesa",
                     { voci: { type: "array", items: { type: "string" } } }, ["voci"]),
        Modules.tool("spesa_elenco", "Legge la lista della spesa", {}, [])
      ]
    end

    def prompt = "- timer_avvia: timer da cucina. spesa_aggiungi, spesa_elenco: la lista della spesa."

    def call_tool(name, args)
      case name
      when "timer_avvia" then start_timer((Float(args.fetch("minuti")) * 60).round, args["nome"])
      when "spesa_aggiungi" then add(clean_items(Array(args["voci"])))
      when "spesa_elenco" then list
      else raise ArgumentError, "strumento sconosciuto: #{name}"
      end
    end

    # API della dashboard, tutte POST con un corpo JSON.
    def api(method, path, body, _headers)
      raise ArgumentError, "richiesta non prevista" unless method == "POST"

      data = JSON.parse(body.to_s)
      raise ArgumentError, "corpo JSON non valido" unless data.is_a?(Hash)

      case path
      when "avvia" then start_timer(data["secondi"].to_i, data["nome"].to_s.gsub(/\s+/, " "))
      when "ferma" then @timers.stop([data["id"].to_s])
      when "allunga" then @timers.extend(data["id"].to_s, data["secondi"].to_i)
      when "aggiungi" then add(Commands.items(Commands.normalize(data["testo"])))
      when "togli" then @shopping.delete(data["nome"].to_s)
      when "comprato" then bought(data["nome"].to_s, data["posto"].to_s)
      when "svuota" then @shopping.clear
      when "proponi" then propose(clean_items([data["nome"]]))
      when "rispondi" then reply_from_page(data)
      else raise ArgumentError, "richiesta non prevista"
      end
      status
    rescue JSON::ParserError
      raise ArgumentError, "corpo JSON non valido"
    end

    def status
      now = @timers.now
      question = pending
      { timers: @timers.all.map { |t| { id: t.id, name: t.name, remaining: (t.ends_at - now.to_f).round(1), total: t.total } },
        shopping: @shopping.all,
        places: @pantry ? Dispensa::PLACES.map { |id, place| { id: id, label: place[:label] } } : [],
        question: question && question.kind != :where ? { id: question.id, text: question.text } : nil }
    end

    private

    # --- Domande in sospeso ---------------------------------------------------------------------

    def pending = @lock.synchronize { @question if @question && Time.now - @question.at < ASK_FOR }

    def ask(kind, items, text)
      @lock.synchronize { @question = Question.new(SecureRandom.hex(4), kind, items, text, Time.now) }
      text
    end

    def take
      @lock.synchronize { @question.tap { @question = nil } }
    end

    def answer(clean)
      question = pending or return nil
      clean = clean.tr(",;", " ").squeeze(" ").strip
      if question.kind == :where && clean.split.size <= 4 && (place = Dispensa::Commands.place_of(clean)) &&
         !clean.match?(Dispensa::Commands::LIST)
        take
        @pantry.add(place, question.items, today: @today.call)
        return "Aggiunto #{Dispensa::PLACES[place][:where]}: #{Dispensa.sentence(question.items)}."
      end
      return (take; "Va bene.") if clean.match?(Commands::NO)

      take # sì, oppure si è passati ad altro: un "sì" detto più tardi non riguarda più questa domanda
      confirm(question) if question.kind != :where && clean.match?(Commands::YES)
    end

    def confirm(question)
      case question.kind
      when :add then add(question.items)
      when :clear
        @shopping.clear
        "Lista della spesa svuotata."
      end
    end

    # Il tasto Sì/No risponde alla domanda che si vede, non a una arrivata nel frattempo.
    def reply_from_page(data)
      question = pending
      raise ArgumentError, "la domanda non è più valida" unless question && question.id == data["id"].to_s

      take
      confirm(question) if data["si"] == true
    end

    # --- Timer ----------------------------------------------------------------------------------

    def timer_command(clean)
      timers = @timers.all
      ringing = timers.select { |t| t.remaining(@timers.now) <= 0 }
      seconds, rest = Duration.extract(clean)
      named = clean.match?(Commands::TIMER)

      return stop(ringing) if ringing.any? && clean.match?(Commands::HUSH)
      return left(timers, clean) if !seconds && clean.match?(/\Aquanto (?:tempo )?manca\b/) && (named || left?(timers, clean))
      return start_timer(seconds, Commands.timer_name(rest)) if seconds && !named && clean.match?(Commands::REMIND)
      return more(timers, clean, seconds) if seconds && clean.match?(Commands::MORE) && !clean.match?(Commands::NEW) && (named || clean.match?(/\A(?:altri|altre|ancora)\b/)) && timers.any?
      return nil unless named
      return stop_named(timers, ringing, clean) if !seconds && clean.match?(Commands::STOP)
      return start_timer(seconds, Commands.timer_name(rest)) if seconds
      return left(timers, clean) if clean.match?(Commands::LEFT)

      # "timer pasta 9": senza unità sono minuti.
      if (m = rest.match(/\b(\d{1,3})\z/))
        return start_timer(m[1].to_i * 60, Commands.timer_name(rest.sub(/\b\d{1,3}\z/, "|")))
      end
      "Per quanto tempo? Per esempio: timer pasta 9 minuti."
    end

    def start_timer(seconds, name)
      timer = @timers.start(seconds, name)
      "Timer#{label(timer, ' ')} avviato: #{Duration.say(seconds)}."
    end

    def label(timer, before = "") = timer.name.empty? ? "" : "#{before}#{timer.name}"

    # I timer nominati nella frase ("la pasta", "quello delle uova").
    def matching(timers, clean)
      words = Dispensa.key(clean)
      timers.select { |t| (key = Dispensa.key(t.name)).any? && (key & words).any? }
    end

    # "quanto manca?" o "quanto manca alla pasta?", ma non "quanto manca a Natale?".
    def left?(timers, clean)
      timers.any? && (clean.match?(/\Aquanto (?:tempo )?manca\z/) || matching(timers, clean).any?)
    end

    def left(timers, clean)
      return "Non ci sono timer attivi." if timers.empty?

      hits = matching(timers, clean)
      (hits.empty? ? timers : hits).map do |timer|
        name = timer.name.empty? ? "Timer" : timer.name.capitalize
        remaining = timer.remaining(@timers.now)
        remaining.positive? ? "#{name}: #{Duration.say(remaining)}." : "#{name}: tempo scaduto."
      end.join(" ")
    end

    def stop(timers)
      @timers.stop(timers.map(&:id))
      timers.size == 1 ? "Timer#{label(timers.first, ' ')} fermato." : "Fermati #{timers.size} timer."
    end

    def stop_named(timers, ringing, clean)
      return "Non ci sono timer attivi." if timers.empty?
      return stop(timers) if clean.match?(Commands::ALL)

      hits = matching(timers, clean)
      hits = ringing if hits.empty?
      hits = timers if hits.empty? && timers.size == 1
      hits.empty? ? "Quale fermo? #{left(timers, '')}" : stop(hits)
    end

    def more(timers, clean, seconds)
      hits = matching(timers, clean)
      hits = timers if hits.empty? && timers.size == 1
      hits = timers.select { |t| t.remaining(@timers.now) <= 0 } if hits.empty?
      return "Quale allungo? #{left(timers, '')}" unless hits.size == 1

      timer = @timers.extend(hits.first.id, seconds)
      "Timer#{label(timer, ' ')} allungato: #{Duration.say(timer.remaining(@timers.now))}."
    end

    # --- Lista della spesa ----------------------------------------------------------------------

    def shopping_command(clean)
      shop = clean.match?(Commands::SHOP)
      if clean.match?(Commands::BOUGHT) && Dispensa::Commands.place_of(clean).nil?
        bought_by_voice(Commands.items(clean.sub(Commands::BOUGHT, "")))
      elsif shop && clean.match?(Commands::CLEAR) then ask_clear
      elsif shop && clean.match?(Commands::ADD) then add(Commands.items(clean.sub(Commands::ADD, "")))
      elsif shop && clean.match?(Commands::REMOVE) then remove(Commands.items(clean.sub(Commands::REMOVE, "")))
      elsif clean.match?(Commands::WHAT_TO_BUY) || (shop && (clean.match?(Commands::SHOW) || clean.match?(/\A(?:la )?lista\b/))) then list
      elsif clean.match?(Commands::BUY) then add(Commands.items(clean.sub(Commands::BUY, "")))
      elsif clean.match?(Commands::FINISHED) then finished(Commands.items(clean.sub(Commands::FINISHED, "")))
      end
    end

    def clean_items(names) = names.flat_map { |name| Commands.items(Commands.normalize(name)) }.first(15)

    def add(names)
      return "Cosa aggiungo alla lista della spesa?" if names.empty?

      @shopping.add(names)
      "Aggiunto alla lista della spesa: #{Dispensa.sentence(names)}."
    end

    def remove(names)
      return "Cosa tolgo dalla lista della spesa?" if names.empty?

      removed, missing = @shopping.remove(names)
      [("Tolto dalla lista della spesa: #{Dispensa.sentence(removed)}." unless removed.empty?),
       ("Nella lista della spesa non trovo #{Dispensa.sentence(missing)}." unless missing.empty?)].compact.join(" ")
    end

    def list
      items = @shopping.all
      items.empty? ? "La lista della spesa è vuota." : "Da comprare: #{Dispensa.sentence(items)}."
    end

    def ask_clear
      items = @shopping.all
      return "La lista della spesa è già vuota." if items.empty?

      ask(:clear, [], "Svuoto la lista della spesa? #{items.size == 1 ? "C'è" : 'Ci sono'}: #{Dispensa.sentence(items)}.")
    end

    # "ho comprato il latte": se è in lista esce, e si chiede dove metterlo. Altrimenti la frase non è nostra.
    def bought_by_voice(names)
      removed, = @shopping.remove(names)
      return nil if removed.empty?

      text = "Tolto dalla lista della spesa: #{Dispensa.sentence(removed)}."
      return text unless @pantry

      "#{text} #{ask(:where, removed, 'Dove lo metto: frigo, congelatore o dispensa?')}"
    end

    def bought(name, place)
      raise ArgumentError, "posto sconosciuto" unless @pantry && Dispensa::PLACES.key?(place)
      raise ArgumentError, "voce non trovata nella lista" unless @shopping.delete(name)

      @pantry.add(place, [name], today: @today.call)
    end

    # "ho finito il latte" quando la dispensa non lo ha: se è ancora in casa la frase è sua (poi vedi after).
    def finished(names)
      return nil if @pantry && names.any? { |name| at_home?(name) }

      propose(names.select { |name| Commands.grocery?(name) })
    end

    def at_home?(name)
      wanted = Dispensa.key(name)
      @pantry.all.values.flatten.any? { |item| (wanted - Dispensa.key(item.name)).empty? }
    end

    def propose(names)
      listed = @shopping.all
      names = names.reject { |name| @shopping.find(listed, name).any? }
      return nil if names.empty?

      ask(:add, names, "Aggiungo #{Dispensa.sentence(names)} alla lista della spesa?")
    end
  end
end

Modules.register("cucina") { Cucina::Module.new }
