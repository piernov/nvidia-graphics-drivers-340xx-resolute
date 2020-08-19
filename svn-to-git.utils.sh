#!/bin/sh
# inspired in parts by http://justatheory.com/computers/vcs/

# revert the last commit on a branch head
undo_branch_head_commit()
{
	git checkout $1
	git reset --hard HEAD^
}

# revert the last commit on a branch head if it is an empty commit
undo_empty_branch_head_commit()
{
	if [ "$(git rev-parse "${1}^{tree}")" = "$(git rev-parse "${1}^^{tree}")" ]; then
		local oldhash=$(git rev-parse "${1}^{commit}")
		local newhash=$(git rev-parse "${1}^^{commit}")
		echo "branch ${1} $oldhash => $newhash"
		echo "update refs/heads/${1} $newhash $oldhash" | git update-ref --stdin
	fi
}

# get the parents of a commit
parents()
{
	git rev-list -n 1 --parents "$1" | awk '{ $1 = ""; print }'
}

# get the children of a commit
children()
{
	git rev-list --all --not "$1"^@ --children | grep $(git rev-parse "$1") | awk '{ $1 = ""; print }'
}

# reparent <commit> <new parent>...
# replaces the old parents
reparent()
{
	local commit g p
	commit=$(git rev-parse $1^{commit})
	g=$commit
	shift
	for p in "$@"
	do
		p="$(git rev-parse $p^{commit})"
		if [ "$commit" = "$p" ]
		then
			echo "Attempting to create self loop on $commit"
			exit 1
		fi
		g="$g $p"
	done
	if grep -q ^$commit .git/info/grafts 2>/dev/null
	then
		sed -i /^$commit/d .git/info/grafts
	fi
	echo "$g" >> .git/info/grafts
}

# add_parent <commit> <new parent>...
# keeps the old parents
add_parent()
{
	local c
	c="$1"
	shift
	reparent $(git rev-list -n 1 --parents $c) "$@"
}

# prepend_parent <commit> <new parent>...
# keeps the old parents
prepend_parent()
{
	local c
	c="$1"
	shift
	local r p
	r=$(git rev-list -n 1 --parents $c | awk '{ print $1 }')
	p=$(git rev-list -n 1 --parents $c | awk '{ $1 = ""; print }')
	reparent $r "$@" $p
}

# remove_parent <commit> <skipthis>
# remove a parent (first occurrence) from a merge commit
remove_parent()
{
	local c skip
	c="$1"
	skip=$(git rev-parse "$2^{commit}")
	local p parents
	parents=
	for p in $(parents $c)
	do
		if [ "$p" = "$skip" ]; then
			skip="found_$skip"
		else
			parents="$parents $p"
		fi
	done
	reparent $c $parents
}

# replace_parent <commit> <from> <to>
# substitute a parent (first occurrence) in a merge commit
replace_parent()
{
	local c f t
	c="$1"
	f=$(git rev-parse "$2^{commit}")
	t=$(git rev-parse "$3^{commit}")
	if [ "$f" = "$t" ]; then
		return
	fi
	local p parents
	parents=
	for p in $(parents $c)
	do
		if [ "$p" = "$f" ]; then
			p=$t
			f="found_$f"
		fi
		parents="$parents $p"
	done
	reparent $c $parents
}

# set parent to grandparent if parent is an empty commit
skip_empty_parent()
{
	if [ "$(git rev-parse "${1}^:")" = "$(git rev-parse "${1}^^:")" ]; then
		reparent $1 $1^^
	fi
}

# clear parent if parent has an empty tree
delete_empty_tree_parent()
{
	if [ "$(git rev-parse "${1}^:")" = "4b825dc642cb6eb9a060e54bf8d69288fbee4904" ]; then
		reparent $1
	fi
}

# delete branch that has an empty tree
delete_empty_tree_branch()
{
	if [ "$(git rev-parse "${1}:")" = "4b825dc642cb6eb9a060e54bf8d69288fbee4904" ]; then
		git branch -D $1
	fi
}

# remote_branch_to_local_branch <remote branch> [<new local branch name>]
remote_branch_to_local_branch()
{
	git branch "${2:-$1}" "${1}"
	git branch -D -r "$1"
}

# inspired by
# http://www.sonatype.com/people/2011/04/goodbye-svn-hello-git/

# find_sametree_ancestor <old tag or branch name> [<parent branch name>]
find_sametree_ancestor()
{
	local tag_ref trunk
	tag_ref="$1"
	trunk="$2"

    local tree current parent merge target_ref p
    tree=$( git rev-parse "$tag_ref": )

    # find the oldest ancestor for which the tree is the same
    # searching all parents of pseudo-merges
    current="$tag_ref"
    while true
    do
        for p in $(parents "$current")
        do
            if [ "$(git rev-parse --quiet --verify "$p":)" = "$tree" ]; then
                current=$p
                continue 2
            fi
        done
        break
    done
    parent=$(git rev-parse "$current");

    if [ -z "$trunk" ]; then
        target_ref=$parent
    else
        # if this ancestor is in trunk then we can just tag it
        # otherwise the tag has diverged from trunk and it's actually more like a
        # branch than a tag
        merge=$( git merge-base "$trunk" $parent );
        if [ "$merge" = "$parent" ]; then
            target_ref=$parent
        else
            echo "tag '$tag_ref' has diverged from '$trunk'" >&2
            target_ref="$tag_ref"
        fi
    fi

    echo "$target_ref"
}

# copy an annotated tag to a new name (at a different commit)
# copy_tag <from_tagname> <to_tagname> [<at>]
copy_tag()
{
	local old new at hash oldhash cmd
	old=$1
	new=$2
	at=$(git rev-parse "${3:-$old}^{commit}")
	oldhash=$(git rev-parse "${old}^{tag}")

	test -n "$oldhash" || { echo "ERROR: not a tag: $old"; return 0; }
	hash=$( (
	echo "object $at"
	echo "type commit"
	echo "tag $new"
	git cat-file -p "$old" | tail -n +4
	) | git hash-object -t tag -w --stdin)
	if [ "$old" != "$new" ]; then
		cmd="create refs/tags/$new $hash"
	else
		cmd="update refs/tags/$new $hash $oldhash"
	fi
	echo "$cmd" | git update-ref --stdin
}

# move an annotated tag (without renaming) to a different commit with the same tree
# move_tag_if_tree_matches <tag> <target>
move_tag_if_tree_matches()
{
	if [ "$(git rev-parse "$1^{tree}")" = "$(git rev-parse "$2^{tree}")" ]; then
		copy_tag "$1" "$1" "$2"
	fi
}

# rename an annotated tag
# rename_tag <from> <to>
rename_tag()
{
	local from to
	from=$1
	to=$2

	git update-ref "refs/tags/$to" "$from" ""
	git tag -d "$from"
}

# create annotated tag "tag" at "target" using commit "commit" for message and metadata
# tag_from_commit <tag> <commit> <target>
tag_from_commit()
{
	local tag tag_ref target_ref
	tag="$1"
	tag_ref="$2"
	target_ref="$3"

    git show -s --pretty='format:%s%n%n%b' "$tag_ref" | \
    env GIT_COMMITTER_NAME="$(  git show -s --pretty='format:%an' "$tag_ref" )" \
        GIT_COMMITTER_EMAIL="$( git show -s --pretty='format:%ae' "$tag_ref" )" \
        GIT_COMMITTER_DATE="$(  git show -s --pretty='format:%ad' "$tag_ref" )" \
        git tag -a -f -F - "$tag" "$target_ref"
}

# create annotated tag using committer, time, and message from branch head commit
# place tag on the oldest commit that has the same tree-ish as the branch head
# useful for converting git svn 'tag' branches to real tags
# branch_to_tag <old branch name> <new tag name> [<parent branch name>]
branch_to_tag()
{
	local tag_ref tag trunk
	tag_ref="$1"
	tag="$2"
	trunk="$3"

	local target_ref
	target_ref="$(find_sametree_ancestor "$tag_ref" "$trunk")"

	tag_from_commit "$tag" "$tag_ref" "$target_ref"

    git branch -D "$tag_ref"
}

# svntag2gittag <old branch name> <new tag name> [<parent branch name>]
svntag2gittag()
{
	branch_to_tag "$@"
}

# convert a tag to a branch, tag annotation gets lost
# tag_to_branch <tag> [<branch>]
tag_to_branch()
{
	local tag branch
	tag="$1"
	branch="${2:-$1}"

	git branch "$branch" "$tag"
	git tag -d "$tag"
}

# delete_tag_if_tree_matches <tag> <other>
delete_tag_if_tree_matches()
{
	test -n "$(git tag --list "$1")" || return 0

	local tree1 tree2
	tree1=$( git rev-parse "$1": )
	tree2=$( git rev-parse "$2": )
	if [ "$tree1" = "$tree2" ]
	then
		git tag -d "$1"
	fi
}

# split a commit by inserting a merge commit of <commit>^ + <merge> before <commit>,
# clearing merge parents from <commit> and tagging the new commit as <tag>
# split_merge <commit> <merge> <tag>
split_merge()
{
	local commit parent merge tag
	commit="$1"
	parent="$commit^1"
	merge="$2"
	tag="$3"

	git checkout -b master $parent
	git authorcommitteremaildate-from-commit $commit \
		git merge --no-stat --no-edit $merge
	git branch -m BRANCH/$tag
	git tag $tag
	reparent $commit $tag
}


# sed_commit_message <commit> <sed expression>
sed_commit_message()
{
	local commit expression oldhash newhash child
	commit="$1"
	expression="$2"
	oldhash=$(git rev-parse "$commit^{commit}")
	newhash=$(git cat-file -p "$oldhash" \
			| sed -e "$expression" \
			| git hash-object -t commit -w --stdin)
	if [ "$oldhash" != "$newhash" ]; then
		git tag "oldmsg/$commit" "$oldhash"
		git tag "newmsg/$commit" "$newhash"
		echo "commit $commit message updated: $oldhash => $newhash"
		for child in $(children $oldhash)
		do
			replace_parent $child $oldhash $newhash
		done
	else
		echo "commit $commit message unchanged"
	fi
}

###########################################################################
###  Rewriting commits/tags/branches without using git filter-branch    ###
###########################################################################

REWRITTEN_SED=${REWRITTEN_SED:-rewritten.sed}

# rewrite_commit_add_parent <commit> <newparent>
rewrite_commit_add_parent()
{
	local oldhash newhash newparent
	newparent=$(git rev-parse "$2^{commit}")
	oldhash=$(git rev-parse "$1^{commit}")
	newhash=$(git cat-file -p "$oldhash" \
			| sed "/^author/iparent $newparent" \
			| sed -f "$REWRITTEN_SED" \
			| git hash-object -t commit -w --stdin)
	if [ "$oldhash" != "$newhash" ]; then
		echo "s/$oldhash/$newhash/g" >> "$REWRITTEN_SED"
	fi
	echo "commit $oldhash + $newparent => $newhash"
}

rewrite_commits()
{
	local commit oldhash newhash
	for commit in "$@"
	do
		oldhash=$(git rev-parse "$commit^{commit}")
		newhash=$(git cat-file -p "$oldhash" \
				| sed -f "$REWRITTEN_SED" \
				| git hash-object -t commit -w --stdin)
		if [ "$oldhash" != "$newhash" ]; then
			echo "s/$oldhash/$newhash/g" >> "$REWRITTEN_SED"
			echo "commit $oldhash => $newhash"
		else
			echo "commit $oldhash (unchanged)"
		fi
	done
}

rewrite_tags()
{
	local tag oldhash newhash
	for tag in "$@"
	do
		oldhash=$(git rev-parse "$tag^{tag}")
		newhash=$(git cat-file -p "$oldhash" \
				| sed -f "$REWRITTEN_SED" \
				| git hash-object -t tag -w --stdin)
		if [ "$oldhash" != "$newhash" ]; then
			echo "tag $tag $oldhash => $newhash"
			echo "update refs/tags/$tag $newhash $oldhash" | git update-ref --stdin
		else
			echo "tag $tag $oldhash (unchanged)"
		fi
	done
}

# only updates the head refs, not the commits
rewrite_branches()
{
	local branch oldhash newhash
	for branch in "$@"
	do
		oldhash=$(git rev-parse "$branch^{commit}")
		newhash=$(echo "$oldhash" | sed -f "$REWRITTEN_SED")
		if [ "$oldhash" != "$newhash" ]; then
			echo "branch $branch $oldhash => $newhash"
			echo "update refs/heads/$branch $newhash $oldhash" | git update-ref --stdin
		else
			echo "branch $branch $oldhash (unchanged)"
		fi
	done
}

###########################################################################

unique_tag_name()
{
	local suffix
	for suffix in "" a b c d e f g h i j k l m n o p q r s t u v w x y z
	do
		if [ -z "$(git tag --list "${1}$suffix")" ]; then
			echo "${1}$suffix"
			return 0
		fi
	done
	echo "could not make unique tag name" >&2
	exit 1
}

find_tag_name()
{
	local commit tag
	commit=$(git rev-parse "${1}^{commit}")
	tag=$(git tag --list --points-at "$commit" | grep -E '^r[0-9]+[a-z]?$' | sort -V | head -n 1)
	test -n "$tag" || tag=$(git tag --list --points-at "$commit" | head -n 1)
	test -n "$tag" || tag="untagged/$commit"
	echo "$tag"
}

classify_commit()
{
	local commit=$1
	local psame=0
	local pother=0
	local tree=$(git rev-parse "$commit:")
	local p

	for p in $(parents "$commit")
	do
		if [ "$(git rev-parse "$p:")" = "$tree" ]; then
			psame=$((psame + 1))
		else
			pother=$((pother + 1))
		fi
	done
	if [ "$psame" = "1" ] && [ "$pother" = "0" ]; then
		echo "E"
	elif [ "$psame" -gt "1" ] && [ "$pother" = "0" ]; then
		echo "EM"
	elif [ "$psame" -ge "1" ] && [ "$pother" -gt "0" ]; then
		echo "PM"
	fi
}

classify_svn_revisions()
{
	local t class
	for t in $(git tag | grep -E '^r[0-9]+[a-z]?$' | sort -V)
	do
		class=$(classify_commit $t)
		if [ -n "$class" ]; then
			git tag "$class/$t" "$t"
			echo "Classified as $class: $t"
		fi
	done
}

find_redundant_parent()
{
	local tag=$1
	local commit=$tag
	local tree=$(git rev-parse "$commit:")
	local parents p q qtag i j redi redq redqtag

	parents=$(parents "$commit")
	j=0
	for p in $parents
	do
		j=$((j + 1))
		if [ "$(git rev-parse "$p:")" = "$tree" ]; then
			i=0
			redi=
			for q in $parents
			do
				i=$((i + 1))
				if [ "$i" != "$j" ]; then
					if git merge-base --is-ancestor "$q" "$p" ; then
						qtag=$(find_tag_name "$q")
						if [ "$2" = "--fix" ]; then
							redi=$i
							redq=$q
							redqtag=$qtag
						else
							echo "Found redundant parent #$i $qtag of $tag"
							git tag "$(unique_tag_name "RP/$qtag/$i")" "$tag"
							git tag "$(unique_tag_name "RC/$tag/$i")" "$q"
						fi
					fi
				fi
			done
			if [ "$2" = "--fix" ] && [ -n "$redi" ]; then
				echo "Removing redundant parent #$redi $redqtag from $tag"
				git tag "$(unique_tag_name "RemovedRP/$redqtag/$redi")" "$tag"
				git tag "$(unique_tag_name "RemovedRC/$tag/$redi")" "$redq"
				remove_parent "$commit" "$redq"
				return 0
			fi
		fi
	done
}

clear_redundant_parent()
{
	find_redundant_parent "$1" --fix
}

remove_all_svn_empty_parents()
{
	local t p etag pptag
	for t in $(git tag | grep -E '^r[0-9]+[a-z]?$' | sort -V)
	do
		for p in $(parents "$t")
		do
			if [ "$(classify_commit $p)" = "E" ]; then
				etag=$(find_tag_name "$p")
				pptag=$(find_tag_name "$p^")
				echo "Replacing empty parent $etag from $t with $pptag"
				git tag "$(unique_tag_name "RemovedEP/$etag")" "$t"
				git tag "$(unique_tag_name "RemovedEC/$t")" "$p"
				replace_parent "$t" "$p" "$p^"
			fi
		done
	done
}

###########################################################################

# tag everything with its svn revision
tag_svn_revisions()
{
    local c svnid
    for c in $(git rev-list --all --date-order --timestamp | sort -n | awk '{print $2}')
    do
	svnid=$(git show -s $c | grep git-svn-id | tail -n 1 | sed -r 's/.*@([0-9]+) .*/\1/')
	#echo "$c $svnid"
	test -z "$svnid" || git tag r${svnid} $c || git tag r${svnid}a $c || git tag r${svnid}b $c || git tag r${svnid}c $c
    done
}

untag_svn_revisions()
{
    local t
    for t in $(git tag | grep -E '^r[0-9]+[a-z]?$' | sort -V)
    do
	git tag -d $t
    done
}

tag_cvs_revisions()
{
	local c i
	i=0
	for c in $(awk '{ print $3 }' .git/cvs-revisions | uniq)
	do
		i="$(($i + 1))"
		git tag "CVSr$i" "$c"
	done
}

untag_cvs_revisions()
{
	local t
	for t in $(git tag | grep -E '^CVSr[0-9]+$')
	do
		git tag -d $t
	done
}

rewrite_history()
{
	local tagfilter tmpd
	tagfilter=${1:-cat}
	if [ ! -f .git/info/grafts ] && [ "${tagfilter}" = "cat" ]; then
		return
	fi
	#git rev-list --all --parents > revlist.old
	tmpd=$(mktemp -d -t gfbXXXXXXXX)
	git config advice.graftFileDeprecated false
	git filter-branch -d "$tmpd/gfb" --tag-name-filter "${tagfilter}" -- --all
	rm -rf "$tmpd"
	rm -f .git/info/grafts
	git for-each-ref --format="%(refname)" refs/original/ | xargs -r -n 1 git update-ref -d
	#git rev-list --all --parents > revlist.new
}
