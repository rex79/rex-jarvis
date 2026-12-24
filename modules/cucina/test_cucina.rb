require "minitest/autorun"
require "tmpdir"
require "json"
ENV["JARVIS_BRAIN"] ||= Dir.mktmpdir("personal")
require_relative "cucina"

class CucinaTest < Minitest::Test
  def setup
    @dir = Dir.mktmpdir
    @now = Time.at(1_800_000_000)
    @pantry = Dispensa::Store.new(File.join(@dir, "dispensa.md"))
    @shopping = Cucina::Shopping.new(File.join(@dir, "spesa.md"))
    @mod = build(@pantry)
    @modules = Modules::Set.new("dispensa" => Dispensa::Module.new(store: @pantry, llm: Object.new), "cucina" => @mod)
  end

  def build(pantry) = Cucina::Module.new(timers: timers, shopping: @shopping, pantry: pantry, today: -> { Date.new(2026, 12, 24) })
  def timers = Cucina::Timers.new(File.join(@dir, "timer.json"), clock: -> { @now })
  def say(text) = @modules.handle(text)&.last&.text
  def post(path, data) = @mod.api("POST", path, JSON.generate(data), {})

  def test_understands_spoken_durations_and_names
    { "Timer pasta 9 minuti" => [540, "pasta"], "metti un timer di 10 minuti per la torta di mele" => [600, "torta di mele"],
      "timer uova un'ora e mezza" => [5400, "uova"], "timer di un'ora e 20" => [4800, ""], "timer due minuti e mezzo" => [150, ""],
      "timer un quarto d'ora" => [900, ""], "timer tre quarti d'ora arrosto" => [2700, "arrosto"], "timer mezz'ora" => [1800, ""],
      "timer riso 1 ora, 20 minuti e 5 secondi" => [4805, "riso"], "timer da ventotto minuti per il pane" => [1680, "pane"],
      "timer 5min tè" => [300, "tè"] }.each do |text, (seconds, name)|
      found, rest = Cucina::Duration.extract(Cucina::Commands.normalize(text))
      assert_equal [seconds, name], [found, Cucina::Commands.timer_name(rest)], text
    end
  end

  def test_timers_survive_a_restart_and_can_be_asked_extended_and_stopped
    assert_equal "Timer pasta avviato: 9 minuti.", say("Timer pasta 9 minuti")
    assert_equal "Timer girare il pollo avviato: 20 minuti.", say("Avvisami tra 20 minuti di girare il pollo")
    @now += 100
    assert_equal %w[pasta girare\ il\ pollo], timers.all.map(&:name)
    assert_equal "Pasta: 7 minuti e 20 secondi.", say("Quanto manca alla pasta?")
    assert_equal "Timer pasta allungato: 9 minuti e 20 secondi.", say("aggiungi 2 minuti al timer della pasta")
    assert_match(/\AQuale fermo\?/, say("ferma il timer"))
    assert_equal "Timer pasta fermato.", say("ferma il timer della pasta")
    assert_equal "Timer avviato: 3 minuti.", say("aggiungi un altro timer di 3 minuti")
    assert_equal "Fermati 2 timer.", say("ferma tutti i timer")
    assert_equal "Non ci sono timer attivi.", say("che timer ci sono?")
  end

  def test_an_expired_timer_rings_until_stopped_then_expires
    say("timer 1 minuto")
    @now += 65
    assert_equal(-5.0, @mod.status[:timers].first[:remaining])
    assert_equal "Timer allungato: 2 minuti.", say("altri 2 minuti")
    @now += 121
    assert_equal "Timer fermato.", say("spegni")
    say("timer 1 minuto")
    @now += 60 + Cucina::Timers::KEEP
    assert_empty @mod.status[:timers]
  end

  def test_other_sentences_are_left_alone
    ["quanto manca a Natale?", "ho finito il libro", "ho comprato una macchina", "aggiungi Mario alla lista degli invitati",
     "aggiungi una spesa di 20 euro", "sì", "no", "spegni", "avvia la musica", "quanto manca?"].each { |text| assert_nil say(text), text }
    say("timer per il frigo 4 minuti")
    assert_equal "Timer frigo fermato.", say("ferma il timer")
    assert_equal "Timer frigo avviato: 4 minuti.", say("metti un timer per il frigo di 4 minuti") # non è un alimento
  end

  def test_bounds
    assert_match(/24 ore/, say("timer 90 ore"))
    Cucina::Timers::MAX.times { say("timer 5 minuti") }
    assert_match(/già 10 timer/, say("timer 5 minuti"))
    File.write(File.join(@dir, "timer.json"), "{rotto")
    assert_empty timers.all
  end

  def test_shopping_list
    assert_equal "Aggiunto alla lista della spesa: pane e due confezioni di uova.", say("Devo comprare il pane e due confezioni di uova")
    say("aggiungi il burro alla lista della spesa")
    say("metti le uova nella lista") # già presente: non raddoppia
    assert_equal "Da comprare: pane, burro e uova.", say("Cosa devo comprare?")
    assert_equal "Tolto dalla lista della spesa: burro.", say("togli il burro dalla lista della spesa")
    assert_includes File.read(File.join(@dir, "spesa.md")), "- pane\n- uova"
    assert_match(/\ASvuoto la lista/, say("svuota la lista della spesa"))
    assert_equal 2, @shopping.all.size
    assert_equal "Lista della spesa svuotata.", say("Sì.")
    assert_empty @shopping.all
  end

  def test_finished_food_is_proposed_and_answer_expires
    say("aggiungi al congelatore i piselli")
    assert_equal "Tolto dal congelatore: piselli. Aggiungo piselli alla lista della spesa?", say("ho finito i piselli")
    assert_equal "Va bene.", say("No, grazie.")
    assert_nil say("sì")
    assert_equal "Aggiungo latte alla lista della spesa?", say("è finito il latte") # non era in dispensa
    assert_equal "Aggiunto alla lista della spesa: latte.", say("sì, grazie")
    assert_nil say("ho finito il latte") # già in lista
    say("ho finito il burro")
    say("quanto manca a Natale?") # si è passati ad altro
    assert_nil say("sì")
    assert_equal %w[latte], @shopping.all
  end

  def test_bought_food_moves_to_the_pantry
    say("devo comprare il pane, il latte e le uova")
    assert_match(/Dove lo metto/, say("ho comprato il pane"))
    assert_equal "Aggiunto in dispensa: pane.", say("in dispensa")
    assert_equal "Aggiunto in frigo: latte. Tolto dalla lista della spesa: latte.", say("ho messo in frigo il latte")
    post("comprato", nome: "uova", posto: "frigo")
    assert_equal %w[latte uova], @pantry.all["frigo"].map(&:name)
    assert_empty @shopping.all
    assert_raises(ArgumentError) { post("comprato", nome: "uova", posto: "frigo") }
  end

  def test_works_without_the_pantry_module
    @modules = Modules::Set.new("cucina" => build(nil))
    say("devo comprare il pane")
    assert_equal "Tolto dalla lista della spesa: pane.", say("ho comprato il pane")
    assert_equal "Aggiungo latte alla lista della spesa?", say("ho finito il latte")
    assert_empty @modules["cucina"].status[:places]
  end

  def test_dashboard_can_start_with_the_module
    @modules.start
    assert_equal %w[timer_avvia spesa_aggiungi spesa_elenco], @mod.tools.map { |t| t.dig(:function, :name) }
    assert_equal "Timer riso avviato: un minuto e 30 secondi.", @mod.call_tool("timer_avvia", "minuti" => 1.5, "nome" => "riso")
  end

  def test_dashboard_api
    timer = post("avvia", secondi: 60, nome: "uova")[:timers].first
    assert_equal ["uova", 60.0], timer.values_at(:name, :remaining)
    assert_equal 120.0, post("allunga", id: timer[:id], secondi: 60)[:timers].first[:remaining]
    assert_empty post("ferma", id: timer[:id])[:timers]
    question = post("proponi", nome: "due confezioni di piselli")[:question]
    assert_raises(ArgumentError) { post("rispondi", id: "altra", si: true) }
    answered = post("rispondi", id: question[:id], si: true)
    assert_equal [["due confezioni di piselli"], nil], answered.values_at(:shopping, :question)
    [["avvia", { secondi: 0 }], ["allunga", { id: "x", secondi: 5 }], ["altro", {}]].each { |path, data| assert_raises(ArgumentError) { post(path, data) } }
    assert_raises(ArgumentError) { @mod.api("GET", "avvia", "", {}) }
    assert_raises(ArgumentError) { @mod.api("POST", "avvia", "[]", {}) }
  end

  def test_a_failing_addition_does_not_hide_the_answer
    broken = Class.new(Modules::Base) { def after(*) = raise("rotto") }.new
    set = Modules::Set.new("dispensa" => Dispensa::Module.new(store: @pantry, llm: Object.new), "rotto" => broken)
    capture_io { assert_equal "Aggiunto in frigo: latte.", set.handle("metti in frigo il latte").last.text }
  end
end
