# TITLE: Jujutsu

alias remove-empty-lines='sed "/^$/d"'

# JJ: Colocate git repo and track trunk
function jj-init() {
	jj git init --colocate && jj git fetch
	trunk=$(jj-trunk)
	if [[ -z "$trunk" ]]; then
		echo "No trunk found (master|main)"
	fi
	jj bookmark track $trunk@origin
}

# JJ: Get closest bookmark to self (bookmark proximity)
function jj-prox() {
	jj log -r '::@ & bookmarks()' -T 'bookmarks.map(|c| c.name() ).join("\n") ++ "\n"' --no-graph -n 1 | uniq | remove-empty-lines | head -n 1
}

# JJ: Get trunk bookmark (master|main)
function jj-trunk() {
	bookmarks=$(jj bookmark list -T 'name ++ "\n"' | remove-empty-lines)
	echo "$bookmarks" | grep -E "^(master|main)$"
}

# JJ: Move closest bookmark to current position
function jj-tug() {
	# Contains duplicates since bookmarks with @origin are also in history
	closest_bookmark=$(jj-prox)
	closest_bookmark_is_trunk=$(echo $closest_bookmark | grep -E "^(master|main)$")
	if [[ -n "${closest_bookmark_is_trunk}" ]]; then
		echo "Close bookmark not found"
		return
	fi

	jj bookmark move "${closest_bookmark}" --to @
}

# JJ: Open MR based on bookmark
function jj-openmr() {
	closest_bookmark=$(jj-prox)
	closest_bookmark_is_trunk=$(echo $closest_bookmark | grep -E "^(master|main)$")
	if [[ -n "${closest_bookmark_is_trunk}" ]]; then
		echo "Close bookmark not found"
		return
	fi

	project_id=$(glab repo view -F json | jq '.id')
	mr_already_exists=$(curl --silent -X GET \
		-H "PRIVATE-TOKEN: ${GITLAB_TOKEN}" \
		-H "Content-Type: application/json" \
		"${GITLAB_BASE_URL}/api/v4/projects/${project_id}/merge_requests?source_branch=${closest_bookmark}&state=opened" | jq -r '.[0].web_url | select(.!=null)')

	if [[ -z "$mr_already_exists" ]]; then
		echo "Merge request does not exist."
		return
	fi

	echo "$mr_already_exists"
	open "$mr_already_exists"
}

# JJ: Create new MR based on bookmark (optional flag: --draft)
function jj-newmr() {
	local draft_flag=false
	local closest_bookmark project_id mr_response mr_already_exists
	local title target_branch payload created_mr web_url

	# Parse arguments
	while [[ $# -gt 0 ]]; do
		case $1 in
			--draft)
				draft_flag=true
				shift
				;;
			*)
				echo "Unknown option: $1"
				return 1
				;;
		esac
	done

	closest_bookmark=$(jj-prox) || return 1
	if [[ -z "$closest_bookmark" || "$closest_bookmark" == master || "$closest_bookmark" == main ]]; then
		print -u2 -r -- "No feature bookmark found. Create one before running jj-newmr."
		return 1
	fi

	project_id=$(glab repo view -F json | jq -er '.id | numbers') || return 1
	mr_response=$(curl --silent --show-error --fail-with-body --get \
		-H "PRIVATE-TOKEN: ${GITLAB_TOKEN}" \
		-H "Content-Type: application/json" \
		--data-urlencode "source_branch=${closest_bookmark}" \
		--data-urlencode "state=opened" \
		"${GITLAB_BASE_URL}/api/v4/projects/${project_id}/merge_requests") || {
		print -u2 -r -- "Failed to check existing merge requests: ${mr_response}"
		return 1
	}
	mr_already_exists=$(print -r -- "$mr_response" | jq -r '.[] | .title') || return 1

	if [[ -n "$mr_already_exists" ]]; then
		echo "Merge request already exists."
		return
	fi

	# Prepare title with optional Draft: prefix
	title="${closest_bookmark}"
	if [[ "$draft_flag" == true ]]; then
		title="Draft: ${closest_bookmark}"
	fi

	# Many glab-cli commands no longer work with jj (esp ones pertaining to MRs)
	# but project based ones still work fine
	target_branch=$(jj-trunk) || return 1
	payload=$(jq -n --arg title "$title" --arg source "$closest_bookmark" --arg target "$target_branch" \
		'{title: $title, source_branch: $source, target_branch: $target, squash: true, remove_source_branch: true}') || return 1
	created_mr=$(curl --silent --show-error --fail-with-body -X POST \
		-H "PRIVATE-TOKEN: ${GITLAB_TOKEN}" \
		-H "Content-Type: application/json" \
		-d "$payload" \
		"$GITLAB_BASE_URL/api/v4/projects/${project_id}/merge_requests") || {
		print -u2 -r -- "Failed to create merge request for '${closest_bookmark}': ${created_mr}"
		if [[ "$created_mr" == *"Source branch does not exist"* ]]; then
			print -u2 -r -- "Run jj-push, then retry jj-newmr."
		fi
		return 1
	}

	web_url=$(print -r -- "$created_mr" | jq -er '.web_url | strings | select(test("^https?://"))') || {
		print -u2 -r -- "GitLab returned no merge request URL: ${created_mr}"
		return 1
	}
	print -r -- "$web_url"
	open "$web_url"
}

# JJ: Push change to bookmark at current change
function jj-push() {
	local bm desc
	bm="$(jj-prox)"
	desc="$(jj log -r @ --no-graph -T description)"

	# If description is empty or just whitespace
	if [[ -z "${desc//[[:space:]]/}" ]]; then
		echo "Setting description to bookmark: $bm"
		jj desc -m "$bm" || return 1
	fi

	jj git push --bookmark "$bm"
}

# JJ: Move bookmark and push
function jj-tugpush() {
	closest_bookmark=$(jj-prox)
	closest_bookmark_is_trunk=$(echo $closest_bookmark | grep -E "^(master|main)$")
	if [[ -n "${closest_bookmark_is_trunk}" ]]; then
		echo "Close bookmark not found"
		return
	fi

	jj-tug
	jj-push
}

# JJ: Used to clean hanging "changes". Only used during git inits. Use with extreme caution.
function jj-clean() {
	jj abandon -r 'root():: ~ ::@ ~ immutable()'
}

# JJ: Get latest trunk and jump to it
function jj-fetch() {
	jj git fetch
	jj new $(jj-trunk)
}

# JJ: Create a new workspace in a sibling dir (name-wtN) and cd into it
function jj-wt() {
	local root base parent n dest
	root=$(jj root) || return 1
	base=$(basename "$root")
	parent=$(dirname "$root")

	n=1
	while [[ -e "${parent}/${base}-wt${n}" ]]; do
		((n++))
	done
	dest="${parent}/${base}-wt${n}"

	jj workspace add "$dest" && cd "$dest"
}

# HIDE: Deprecated JJ: Sync remote, creates new change and creates bookmark
function jj-mark() {
	jj git fetch
	jj new master
	jj bookmark create $1
}
