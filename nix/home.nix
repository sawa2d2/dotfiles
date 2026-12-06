{ pkgs, molokai, ... }:

{
  home.stateVersion = "26.05";

  # CLI packages, plus mpv on Linux; existing dotfiles remain unmanaged by
  # Home Manager.
  home.packages = with pkgs; [
    fzf
    delta
    zoxide
    tmux
    neovim
    ripgrep
    jq
    git
    git-lfs
    gh
    tree
    shellcheck
    shfmt
    gnumake
    ruff
    pyright
  ] ++ pkgs.lib.optionals pkgs.stdenv.hostPlatform.isLinux [
    blesh
    # Claude Code /copy and image paste use xclip (not xsel), e.g. over ssh -X.
    xclip
    # Ubuntu's mpv is too old for the private.d mpv.conf. Without nixGL it
    # cannot load the host GPU drivers and renders in software, which is
    # all ssh -X offers anyway.
    mpv
  ] ++ pkgs.lib.optionals pkgs.stdenv.hostPlatform.isDarwin [
    # app-read uses Python's standard library; Peekaboo is installed separately.
    python3
    # Neovim's ime-switch.lua switches the input source with macism.
    macism
  ];

  # Neovim plugins, installed in the native package discovery path.
  home.file.".local/share/nvim/site/pack/dotfiles/start/nvim-cmp".source = pkgs.vimPlugins.nvim-cmp;
  home.file.".local/share/nvim/site/pack/dotfiles/start/cmp-nvim-lsp".source = pkgs.vimPlugins.cmp-nvim-lsp;
  home.file.".local/share/nvim/site/pack/dotfiles/start/cmp-buffer".source = pkgs.vimPlugins.cmp-buffer;
  home.file.".local/share/nvim/site/pack/dotfiles/start/cmp-path".source = pkgs.vimPlugins.cmp-path;
  home.file.".local/share/nvim/site/pack/dotfiles/start/plenary-nvim".source = pkgs.vimPlugins.plenary-nvim;
  home.file.".local/share/nvim/site/pack/dotfiles/start/telescope-nvim".source = pkgs.vimPlugins.telescope-nvim;
  home.file.".local/share/nvim/site/pack/dotfiles/start/neo-tree-nvim".source = pkgs.vimPlugins.neo-tree-nvim;
  home.file.".local/share/nvim/site/pack/dotfiles/start/nui-nvim".source = pkgs.vimPlugins.nui-nvim;
  home.file.".local/share/nvim/site/pack/dotfiles/start/gitsigns-nvim".source = pkgs.vimPlugins.gitsigns-nvim;
  home.file.".local/share/nvim/site/pack/dotfiles/start/diffview-nvim".source = pkgs.vimPlugins.diffview-nvim;
  home.file.".local/share/nvim/site/pack/dotfiles/start/vim-illuminate".source = pkgs.vimPlugins.vim-illuminate;
  home.file.".local/share/nvim/site/pack/dotfiles/start/conflict-marker-vim".source = pkgs.vimPlugins.conflict-marker-vim;
  home.file.".local/share/nvim/site/pack/dotfiles/start/persistence-nvim".source = pkgs.vimPlugins.persistence-nvim;
  home.file.".local/share/nvim/site/pack/dotfiles/start/ale".source = pkgs.vimPlugins.ale;

  # Zsh plugins, sourced from stable Home Manager-managed paths.
  home.file.".local/share/zsh/plugins/zsh-autosuggestions".source = "${pkgs.zsh-autosuggestions}/share/zsh-autosuggestions";
  home.file.".local/share/zsh/plugins/zsh-syntax-highlighting".source = "${pkgs.zsh-syntax-highlighting}/share/zsh-syntax-highlighting";

  # Vim's native package layout; do not replace the existing Vim configuration.
  home.file.".vim/pack/tpope/start/surround".source = pkgs.vimPlugins.vim-surround;
  home.file.".vim/pack/dotfiles/start/ale".source = pkgs.vimPlugins.ale;

  # Share exactly the same Molokai theme between Vim and Neovim.
  home.file.".vim/colors/molokai.vim".source = "${molokai}/colors/molokai.vim";
  home.file.".config/nvim/colors/molokai.vim".source = "${molokai}/colors/molokai.vim";

  # Keep the path sourced by both Bash and Zsh unchanged.

  programs.home-manager.enable = true;
}
