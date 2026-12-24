require "minitest/autorun"
require "tmpdir"
ENV["JARVIS_BRAIN"] = Dir.mktmpdir("brain")
require_relative "../lib/tools/filesystem"
require_relative "../lib/tools/notes"

class ToolsTest < Minitest::Test
  def test_blocks_paths_outside_brain
    assert_raises(RuntimeError) { Filesystem.read_file("/etc/passwd") }
    assert_raises(RuntimeError) { Filesystem.read_file("../../etc/passwd") }
  end

  def test_save_and_read_note
    Notes.save("Idea Uno", "testo di prova")
    assert_includes Filesystem.list_files("."), "idea-uno.md"
    assert_includes Filesystem.read_file("idea-uno.md"), "testo di prova"
  end

  def test_cosine
    assert_in_delta 1.0, Notes.cosine([1, 2], [1, 2]), 1e-6
    assert_in_delta 0.0, Notes.cosine([1, 0], [0, 1]), 1e-6
  end

  def test_split_respects_chunk_size
    text = (["parola " * 60] * 6).join("\n\n")
    assert Notes.split(text).all? { |c| c.length <= Notes::CHUNK_CHARS * 2 }
  end

  # Sostituisce Ollama.embed per la durata del blocco: niente rete nei test.
  def with_embed(fake)
    original = Ollama.method(:embed)
    Ollama.define_singleton_method(:embed) { |texts, **| fake.call(texts) }
    capture_io { yield }
  ensure
    Ollama.define_singleton_method(:embed, original)
  end

  def brain_with(files)
    Dir.mktmpdir do |dir|
      files.each_with_index do |(name, text), i|
        path = File.join(dir, name)
        File.write(path, text)
        File.utime(Time.at(1000 + i), Time.at(1000 + i), path)
      end
      yield Notes.new(dir), dir
    end
  end

  def indexed(notes) = notes.load_index.map { |c| c["file"] }.uniq.sort

  def test_index_embeds_in_small_batches
    text = (["parola " * 100] * 10).join("\n\n")
    sizes = []
    brain_with("a.md" => text) do |notes, _|
      with_embed(->(t) { sizes << t.size; t.map { [1.0] } }) { notes.build_index }
      assert_equal Notes.split(text).size, notes.load_index.size
      assert_equal Notes.split(text), notes.load_index.map { |c| c["text"] }
    end
    assert_operator sizes.size, :>, 1
    assert_operator sizes.max, :<=, Notes::EMBED_BATCH
  end

  def test_index_keeps_progress_when_the_model_fails_and_resumes
    brain_with("vecchia.md" => "uno", "nuova.md" => "due") do |notes, dir|
      failing = ->(t) { t.first.include?("uno") ? raise(Ollama::Unavailable, "lento") : t.map { [1.0] } }
      with_embed(failing) { assert_raises(Ollama::Unavailable) { notes.build_index } }
      assert_equal ["nuova.md"], indexed(notes)

      seen = []
      with_embed(->(t) { seen.concat(t); t.map { [1.0] } }) { notes.build_index }
      assert_equal ["search_document: uno"], seen
      assert_equal ["nuova.md", "vecchia.md"], indexed(notes)
      assert_empty Dir.glob(File.join(dir, ".jarvis_index.json.*"))
    end
  end

  def test_index_drops_deleted_and_emptied_files
    brain_with("a.md" => "uno", "b.md" => "due", "c.md" => "tre") do |notes, dir|
      with_embed(->(t) { t.map { [1.0] } }) do
        notes.build_index
        File.delete(File.join(dir, "a.md"))
        File.write(File.join(dir, "b.md"), "")
        notes.build_index
      end
      assert_equal ["c.md"], indexed(notes)
    end
  end
end
