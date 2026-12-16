# `wt new` and `wt cd` print a worktree path on stdout; wrap the command so an
# interactive shell cd's into it. `wt cd -` is answered here, since only the shell
# knows where it was. Every other verb (and any failure — nothing is printed, so
# $dir is empty) passes straight through to the binary untouched.
function wt -d "git worktree manager (cd's on new / cd)"
    # --help prints text, not a path.
    if contains -- "$argv[1]" new cd; and not contains -- --help $argv; and not contains -- -h $argv
        set -l dir
        if test "$argv" = "cd -"
            if not test -d "$__wt_previous"
                set -l gone
                test -n "$__wt_previous"; and set gone ": $__wt_previous is gone"
                echo "wt: no previous directory to return to$gone" >&2
                return 1
            end
            set dir $__wt_previous
        else
            set dir (command wt $argv)
            or return
        end
        # Not fish's own `cd -`, which any plain cd in between would redirect.
        if test -d "$dir"; and test "$dir" != "$PWD"
            set -l from $PWD
            cd $dir
            and set -g __wt_previous $from
        end
        return
    end
    command wt $argv
end

# Names come from the binary, which owns the layout and discovery; a duplicate
# scan here would drift from it.
function __wt_names
    command wt list --name $argv 2>/dev/null
end

# carapace completes another tool called wt (worktrunk), and its integration, sourced
# after this file, would erase the completions below.
set -gx CARAPACE_EXCLUDES wt

complete -c wt -f

complete -c wt -n __fish_use_subcommand -a new -d 'Start a worktree, or reopen a closed one'
complete -c wt -n __fish_use_subcommand -a land -d 'Land in the default branch, then close'
complete -c wt -n __fish_use_subcommand -a promote -d 'Move the branch to the primary checkout'
complete -c wt -n __fish_use_subcommand -a close -d 'Remove the folder, keep the work on the branch'
complete -c wt -n __fish_use_subcommand -a clean -d 'Pick worktrees to close or drop, sweep finished branches'
complete -c wt -n __fish_use_subcommand -a drop -d 'Throw a worktree and its branch away'
complete -c wt -n __fish_use_subcommand -a list -d 'List worktrees, open and closed'
complete -c wt -n __fish_use_subcommand -a cd -d 'cd into an open worktree, or the primary checkout'

complete -c wt -n '__fish_seen_subcommand_from land' -l dry-run -d 'Say what would happen'
complete -c wt -n '__fish_seen_subcommand_from land' -l abort-on-conflict -d 'Abort the rebase on conflict instead of pausing'
complete -c wt -n '__fish_seen_subcommand_from land' -l continue -d 'Continue a paused rebase'
complete -c wt -n '__fish_seen_subcommand_from land' -l abort -d 'Abort a paused rebase'
complete -c wt -n '__fish_seen_subcommand_from land' -l draft -d 'Open a draft PR'
complete -c wt -n '__fish_seen_subcommand_from land' -l pr -d 'Open a PR ready for review'
complete -c wt -n '__fish_seen_subcommand_from land' -l green -d 'Open a PR and merge it on green'
complete -c wt -n '__fish_seen_subcommand_from land' -l title -x -d 'PR title'
complete -c wt -n '__fish_seen_subcommand_from land' -l body-file -r -F -d 'PR body, from a file'
complete -c wt -n '__fish_seen_subcommand_from land' -l timeout -x -d 'How long --green waits for checks'
complete -c wt -n '__fish_seen_subcommand_from land' -l rebase -d 'Primary checkout: rebase onto origin first'
complete -c wt -n '__fish_seen_subcommand_from land' -l branch -x -d 'Primary checkout: the new branch for a PR'
complete -c wt -n '__fish_seen_subcommand_from clean' -l all -d 'Every repository under the root'
complete -c wt -n '__fish_seen_subcommand_from clean' -l dry-run -d 'List what could be closed'
complete -c wt -n '__fish_seen_subcommand_from clean' -l yes -d 'Close every one listed, without picking'
complete -c wt -n '__fish_seen_subcommand_from clean' -l finished -d 'Only those whose work landed or merged'
complete -c wt -n '__fish_seen_subcommand_from list' -l all -d 'Every repository under the root'
complete -c wt -n '__fish_seen_subcommand_from list' -l open -d 'Open worktrees only'
complete -c wt -n '__fish_seen_subcommand_from list' -l json -d 'JSON output'
complete -c wt -n '__fish_seen_subcommand_from list' -l name -d 'Names only'

complete -c wt -n '__fish_seen_subcommand_from new land promote close drop list' \
    -a '(__wt_names)' -d Worktree
complete -c wt -n '__fish_seen_subcommand_from cd' -a '(__wt_names --open)' -d Worktree
complete -c wt -n '__fish_seen_subcommand_from cd' -a - -d 'Back to where you were'
