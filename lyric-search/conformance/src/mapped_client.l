//! `MappedClient`: a `Search.SearchClient` that gives `createIndex` an engine's index
//! declarations when the caller passes none, and forwards every other call
//! unchanged.  It is how the conformance factory supplies what Elasticsearch
//! (`keyword` fields) and Meilisearch (`filterableAttributes`,
//! `sortableAttributes`) need, through the `mappingJson` argument the interface
//! documents, without a case of the suite changing.
@runtime_checked
@io
package Search.Fakes

import Std.Core
import Search

// A Search.SearchClient that gives `createIndex` the suite's mapping when the caller
// passes none and otherwise forwards every call unchanged.
@stable(since = "0.1")
pub ref record MappedClient {
  inner: Search.SearchClient
  mapping: String
}

impl Search.SearchClient for MappedClient {
  async func index(doc: in Search.SearchDocument): Result[Search.IndexResult, Search.SearchError]
    requires: doc.index.length > 0
  {
    return await self.inner.index(doc)
  }
  async func indexBatch(docs: in slice[Search.SearchDocument]): Result[slice[Search.IndexResult], Search.SearchError] {
    return await self.inner.indexBatch(docs)
  }
  async func search(query: in Search.SearchQuery): Result[Search.SearchResult, Search.SearchError]
    requires: query.index.length > 0
  {
    return await self.inner.search(query)
  }
  async func suggest(
    index: in String, text: in String, field: in String, size: in Int
  ): Result[Search.SuggestResult, Search.SearchError]
    requires: index.length > 0
    requires: field.length > 0
  {
    return await self.inner.suggest(index, text, field, size)
  }
  async func delete(index: in String, id: in String): Result[Unit, Search.SearchError]
    requires: index.length > 0
  {
    return await self.inner.delete(index, id)
  }
  async func deleteIndex(index: in String): Result[Unit, Search.SearchError]
    requires: index.length > 0
  {
    return await self.inner.deleteIndex(index)
  }
  async func exists(index: in String, id: in String): Result[Bool, Search.SearchError]
    requires: index.length > 0
  {
    return await self.inner.exists(index, id)
  }
  async func createIndex(index: in String, mappingJson: in String): Result[Unit, Search.SearchError]
    requires: index.length > 0
  {
    val mapping = if mappingJson.length == 0 { self.mapping } else { mappingJson }
    return await self.inner.createIndex(index, mapping)
  }
}
