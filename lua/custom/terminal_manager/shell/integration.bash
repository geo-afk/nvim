# Shell integration for bash, loaded by custom.terminal_manager in place of
# ~/.bashrc, which it reads first.
#
# Tells Neovim where each prompt, command and output starts (OSC 133), how the
# command ended, and which folder the shell is in (OSC 7).

if [ -n "$NVIM_TERM_LOGIN" ]; then
  unset NVIM_TERM_LOGIN
  [ -r /etc/profile ] && . /etc/profile
  for __nvim_file in ~/.bash_profile ~/.bash_login ~/.profile; do
    if [ -r "$__nvim_file" ]; then
      . "$__nvim_file"
      break
    fi
  done
  unset __nvim_file
else
  [ -r /etc/bash.bashrc ] && . /etc/bash.bashrc
  [ -r ~/.bashrc ] && . ~/.bashrc
fi

if [ -z "$__nvim_term" ] && [ -n "$PS1" ]; then
  __nvim_term=1
  __nvim_ran=
  __nvim_user=("${PROMPT_COMMAND[@]}")

  __nvim_cwd() {
    local LC_ALL=C path=$PWD out= c i
    # Git Bash and MSYS2 say /c/dir for C:\dir.
    if [ -n "$MSYSTEM" ]; then path=$(cygpath -m "$PWD"); fi
    for ((i = 0; i < ${#path}; i++)); do
      c=${path:i:1}
      case $c in
        [a-zA-Z0-9/._~:-]) out+=$c ;;
        *) printf -v c '%%%02X' "'$c"; out+=${c: -3}; ;;
      esac
    done
    printf '\e]7;file:///%s\a' "${out#/}"
  }

  __nvim_prompt() {
    local code=$? cmd
    if [ -n "$__nvim_ran" ]; then printf '\e]133;D;%s\a' "$code"; else printf '\e]133;D\a'; fi
    __nvim_ran=
    for cmd in "${__nvim_user[@]}"; do
      (exit "$code")
      eval "$cmd"
    done
    printf '\e]133;A\a'
    __nvim_cwd
    # Prompts such as starship write PS1 anew every time.
    [[ $PS1 == *'133;B'* ]] || PS1+='\[\e]133;B\a\]'
    return "$code"
  }

  PROMPT_COMMAND=__nvim_prompt
  # Read just before a command runs; the first part only sets a variable.
  PS0='${__nvim_term:$((__nvim_ran = 1, 0)):0}\e]133;C\a'"$PS0"
fi
