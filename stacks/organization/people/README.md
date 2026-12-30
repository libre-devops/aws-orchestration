# People

YAML files in this folder hold the real users of IAM Identity Center and the email address of each
member account. Git ignores them, so names and addresses stay out of the repository. Start from
[`../people.example.yaml`](../people.example.yaml).

To keep the files somewhere private that is backed up, leave this folder empty and point the stack
at another one: `export TF_VAR_people_path=/path/to/private/people`.
