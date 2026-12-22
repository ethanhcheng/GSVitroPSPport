# Read the original RPG Maker message format and retain its ordered hash records.
class OrderedHash < Hash
  def self._load(data)
    keys, values = Marshal.load(data)
    hash = new
    keys.zip(values) { |key, value| hash[key] = value }
    hash
  end

  def _dump(_depth)
    Marshal.dump([keys, values])
  end
end

ARGV.each do |path|
  catalog = File.open(path, "rb") { |file| Marshal.load(file) }
  next unless catalog.is_a?(Array)
  directory = File.dirname(path)
  base = File.join(directory, File.basename(path, ".dat") + ".psp-msg")
  index = nil
  File.open(base + ".bin", "wb") do |file|
    write_record = lambda do |object|
      next nil unless object
      offset = file.pos
      Marshal.dump(object, file)
      offset
    end
    sections = catalog[1..].map(&write_record)
    maps = catalog[0]&.map(&write_record)
    index = [maps, sections]
  end
  File.binwrite(base + ".idx", Marshal.dump(index))
  puts "Indexed #{File.basename(path)}"
end
