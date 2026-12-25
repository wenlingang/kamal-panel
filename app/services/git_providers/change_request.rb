module GitProviders
  # A pull / merge request a deploy brings live, found in the merge or squash commit's message
  # (no extra API call). number is the request's number in the app's own repository.
  ChangeRequest = Data.define(:number, :title, :web_url)
end
