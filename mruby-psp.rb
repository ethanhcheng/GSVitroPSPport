# Minimal interpreter for the Settings probe. The host build supplies mrbc.
MRuby::CrossBuild.new('playstationportable') do |conf|
  conf.toolchain :gcc

  bin = File.join(ENV.fetch('PSPDEV'), 'bin')
  conf.cc.command = File.join(bin, 'psp-gcc')
  conf.cc.flags << %w[-O1 -G0 -D_PSP_FW_VERSION=600]
  conf.archiver.command = File.join(bin, 'psp-ar')
  conf.linker.command = File.join(bin, 'psp-gcc')
  conf.bins = []
  conf.gem core: 'mruby-compiler'
end
